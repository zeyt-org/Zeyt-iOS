import SwiftUI

/// «Подтвердите этот iPhone» (owner): after signing in to an account that already has
/// a security key, in the sign-in steps' look. The QR first — another phone or computer scans it; then 8 digits from a
/// device without a camera, the recovery code, and, when nothing is left, a new key behind the password and a letter.
/// «Позже» closes it until the next launch; «Аккаунт» keeps a row to come back.
struct KeysConfirmStep: View {
    @ObservedObject var keys: KeysStore
    let later: () -> Void
    private enum Page { case main, code, recovery, replace, replacePassword, replaceCode }
    @State private var page = Page.main
    @State private var text = ""
    @FocusState private var focus: AuthFocus?
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var waiting: KeysStore.Unconfirmed {
        if case .unconfirmed(let value) = keys.phase { return value }
        return KeysStore.Unconfirmed(otherDevices: 0, hasBackup: false)
    }

    var body: some View {
        Group {
            if let wait = keys.keyWait {
                waitStep(wait)
            } else {
                switch page {
                case .main: main
                case .code: codeStep
                case .recovery: recoveryStep
                case .replace: replaceStep
                case .replacePassword: replacePasswordStep
                case .replaceCode: replaceCodeStep
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear { if waiting.otherDevices > 0 { keys.startLink() } }
        .onChange(of: page) { _ in text = ""; keys.clearNotice() }
    }

    // MARK: Main

    /// One thing to do on the screen (iOS 26): the QR another device scans, or — with none left — the
    /// recovery code. The rest is one glass menu; «Позже» is the ✕ in the corner.
    private var main: some View {
        let others = waiting.otherDevices > 0
        let subtitle = waiting.replaced ? Strings.Keys.replacedSubtitle : others ? Strings.Keys.confirmScan : Strings.Keys.confirmNoDevices
        return AuthStep(title: Strings.Keys.confirmTitle, subtitle: subtitle, busy: keys.busy, close: { keys.cancelLink(); later() }) {
            if others { linkArea.padding(.top, 8) }
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            if others {
                AuthOtherWays {
                    if keys.canReturn {
                        Button(Strings.Keys.returnAction, systemImage: PasskeyDevice.biometry == "Touch ID" ? "touchid" : "faceid") { returnAccess() }
                    }
                    if keys.passkeyConfirms {
                        Button(Strings.Passkey.signIn(PasskeyDevice.biometry), systemImage: "person.badge.key") { confirmByPasskey() }
                    }
                    Button(Strings.Keys.enterDigits, systemImage: "number") { page = .code }
                    if waiting.hasBackup {
                        Button(Strings.Keys.useRecoveryCode, systemImage: "key") { page = .recovery }
                    } else {
                        Button(Strings.Keys.noRecoveryCodeMade, systemImage: "key") {}.disabled(true)
                    }
                    Button(Strings.Keys.noAccess, systemImage: "lock.trianglebadge.exclamationmark") { page = .replace }
                }
            } else if keys.canReturn {
                // This phone's own key: the prompt came by itself once, and was cancelled or did not know the person.
                AuthPrimaryButton(title: Strings.Keys.returnAction, busy: keys.busy) { returnAccess() }
                AuthOtherWays {
                    if keys.passkeyConfirms {
                        Button(Strings.Passkey.signIn(PasskeyDevice.biometry), systemImage: "person.badge.key") { confirmByPasskey() }
                    }
                    if waiting.hasBackup { Button(Strings.Keys.useRecoveryCode, systemImage: "key") { page = .recovery } }
                    Button(Strings.Keys.newKey, systemImage: "lock.trianglebadge.exclamationmark") { page = .replace }
                }
            } else if keys.passkeyConfirms {
                // A new key would delete the passkey with the copy it opens: it comes first.
                AuthPrimaryButton(title: Strings.Passkey.signIn(PasskeyDevice.biometry), busy: keys.busy) { confirmByPasskey() }
                AuthOtherWays {
                    if waiting.hasBackup { Button(Strings.Keys.useRecoveryCode, systemImage: "key") { page = .recovery } }
                    Button(Strings.Keys.newKey, systemImage: "lock.trianglebadge.exclamationmark") { page = .replace }
                }
            } else if waiting.hasBackup {
                AuthPrimaryButton(title: Strings.Keys.useRecoveryCode) { page = .recovery }
                AuthSecondaryButton(title: Strings.Keys.noRecoveryCode) { page = .replace }
            } else {
                AuthPrimaryButton(title: Strings.Keys.newKey) { page = .replace }
            }
        }
    }

    private func returnAccess() { Task { _ = await keys.returnAccess() } }
    private func confirmByPasskey() { Task { _ = await keys.restorePasskey() } }

    /// The QR, made anew shortly before the relay forgets it: no countdown to watch.
    @ViewBuilder private var linkArea: some View {
        VStack(spacing: 16) {
            switch keys.link {
            case .showing(let qr, let expires):
                AuthQRCard(text: qr)
                    .task(id: expires) {
                        let left = expires.timeIntervalSinceNow - 15
                        if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
                        guard !Task.isCancelled else { return }
                        keys.cancelLink(); keys.startLink()
                    }
            case .codeAccepted, .finishing:
                VStack(spacing: 12) {
                    ProgressView()
                    Text(Strings.Keys.waitingForApproval).font(.subheadline).foregroundStyle(muted).multilineTextAlignment(.center)
                }.frame(minHeight: 240)
            case .failed(let message):
                VStack(spacing: 12) {
                    AuthNotice(text: message)
                    Button(Strings.Common.retry) { keys.startLink() }.appButton()
                }.frame(minHeight: 240)
            case .idle, .starting:
                ProgressView().frame(minHeight: 260)
            }
        }.frame(maxWidth: .infinity)
    }

    // MARK: Pages

    private var codeStep: some View {
        AuthStep(title: Strings.Keys.digitsTitle, subtitle: Strings.Keys.digitsSubtitle, back: { page = .main }, busy: keys.busy) {
            AuthField(placeholder: "0000 0000", text: $text, focus: $focus, id: .code, kind: .number, content: .oneTimeCode, submit: .go) { submitCode() }
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.next, busy: keys.busy, enabled: text.filter(\.isNumber).count == 8) { submitCode() }
        }
        .onAppear { focus = .code }
        .onChange(of: text) { value in
            let digits = String(value.filter(\.isNumber).prefix(8))
            let shown = digits.count > 4 ? digits.prefix(4) + " " + digits.dropFirst(4) : Substring(digits)
            if String(shown) != value { text = String(shown) }
        }
    }
    private func submitCode() {
        Task { if await keys.enterCode(text) { page = .main } }
    }

    private var recoveryStep: some View {
        KeysCodeEntry(action: Strings.Keys.restore, back: { page = .main }, busy: keys.busy, progress: Strings.Keys.restoring, notice: keys.notice,
                      passwords: KeysPasswords.of(keys), clear: { keys.clearNotice() }) { code in _ = await keys.restore(code: code) }
    }

    /// When the new key takes effect: the service makes it wait while one of the account's devices could stop it
    /// (`replace_waits_until`).
    private var newKeyWhen: String {
        waiting.otherDevices > 0 ? Strings.KeepAccess.keyOn(WaitDay.day(Date().addingTimeInterval(SignInFlow.waitLength))) : Strings.KeepAccess.keyNow
    }
    /// What a new key costs is a step of its own, before the password: together the field was under the button, out of sight.
    private var replaceStep: some View {
        AuthStep(title: Strings.Keys.newKeyTitle, subtitle: newKeyWhen + "\n\n" + Strings.KeepAccess.keyNote, back: { page = .main }) {
            KeysLossList().padding(.bottom, 12)
        } actions: {
            AuthPrimaryButton(title: Strings.Common.next) { page = .replacePassword }
        }
    }
    private var replacePasswordStep: some View {
        AuthStep(title: Strings.Keys.newKeyTitle, subtitle: newKeyWhen, back: { page = .replace }, busy: keys.busy) {
            AuthField(placeholder: Strings.Account.currentPassword, text: $text, focus: $focus, id: .password, kind: .password, content: .password, submit: .go) { submitReplace() }
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.newKey, busy: keys.busy, enabled: !text.isEmpty, destructive: true) { submitReplace() }
        }.onAppear { focus = .password }
    }
    private func submitReplace() {
        guard !text.isEmpty else { return }
        Task { if await keys.replaceStart(password: text) { page = .replaceCode } }
    }

    /// A new key without a confirmed device waits 7 days on the service (package Г): what is left is to wait, or to take
    /// it back.
    private func waitStep(_ wait: PendingAction) -> some View {
        AuthStep(title: Strings.KeepAccess.keyWaitTitle(WaitDay.day(wait.endsAt, endsSentence: false)), subtitle: Strings.KeepAccess.keyWaitNote, busy: keys.busy) {
            KeysLossList().padding(.bottom, 12)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done) { later() }
            AuthSecondaryButton(title: Strings.Keys.keyWaitCancel, destructive: true) { Task { if await keys.cancelKeyWait() { page = .main } } }
        }
    }

    private var replaceCodeStep: some View {
        AuthStep(title: Strings.Auth.codeTitle, subtitle: Strings.Keys.newKeyCodeSubtitle, back: { keys.cancelReplace(); page = .replacePassword }, busy: keys.busy) {
            AuthCodeBoxes(code: $text, focus: $focus)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done, busy: keys.busy, enabled: text.count == 6) { Task { _ = await keys.replaceConfirm(code: text) } }
        }
        .onAppear { focus = .code }
        .onChange(of: text) { value in if value.count == 6 && !keys.busy { Task { _ = await keys.replaceConfirm(code: value) } } }
    }
}
