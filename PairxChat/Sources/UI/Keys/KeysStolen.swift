import SwiftUI

/// «Устройство украдено», in the sign-in steps' look: the device is disconnected
/// at once, then the account key is replaced with the history kept. The journal says which step comes next (KeysStore),
/// so the sheet can be closed at any of them; «Замена ключа не закончена» in «Аккаунт» comes back to it.
struct KeysStolenSheet: View {
    @ObservedObject var keys: KeysStore
    @ObservedObject var model: AccountPresentation
    /// The device just said to be stolen; nil: the replacement goes on.
    let session: AccountSession?
    let close: () -> Void
    /// Past what the journal does not tell apart: the word that the device is disconnected, and the code's offer.
    @State private var goesOn = false
    @State private var code: String?
    /// The code the account has is being typed (`currentCodeServes`).
    @State private var entering = false
    @State private var password = ""
    @State private var newPassword = ""
    @State private var letter = ""
    /// The sheet was closed after the letter was asked for: no password is kept anywhere, and the new one is asked again.
    @State private var asksAgain = false
    @State private var sentAt = Date()
    /// The device is being disconnected: until there is an answer, or none, nothing is said of it.
    @State private var asking = false
    /// Everything was done while the last step was on the screen.
    @State private var replaced = false
    @State private var ending: AccountSession?
    @FocusState private var focus: AuthFocus?
    private var sessions: SessionsStore { model.sessions }
    private var accent: Color { Color(uiColor: .pairxAccent) }
    private var muted: Color { Color(uiColor: .pairxMuted) }

    private var name: String {
        let kept = keys.replacement?.name ?? ""
        return session?.title ?? (kept.isEmpty ? Strings.Sessions.device : kept)
    }
    /// The device asked about is the one the journal is of.
    private var begun: Bool { session == nil || session?.keyDevice == keys.replacement.map { KeysAPI.hex($0.stolen) } }

    var body: some View {
        Group {
            if replaced {
                done
            } else if let replacement = keys.replacement, begun {
                switch replacement.step {
                case .disconnect: if asking { question } else { unsure }
                case .sessions: if goesOn { sessionsStep } else { disconnected }
                case .history: history
                case .code: codeStep
                case .password: if keys.awaitingReplaceCode { letterStep } else { passwordStep }
                case .finishing: done
                }
            } else {
                question
            }
        }
        .holdsSheet(keys.busy || code != nil || entering)
        .onChange(of: keys.replacement?.step) { step in
            // Of the last step the notice is its own: which of the typed passwords is the account's now.
            if step == .finishing { replaced = true; password = ""; newPassword = ""; letter = "" } else { keys.clearNotice() }
        }
        // The key may have turned out to be replaced already, by a try whose answer was lost.
        .onAppear { if keys.replacement?.switched == true { replaced = true } }
    }

    private func picture(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 72, weight: .light)).foregroundStyle(color)
            .frame(maxWidth: .infinity).padding(.top, 40).accessibilityHidden(true)
    }

    // MARK: 1, 2. The device is disconnected

    private var question: some View {
        AuthStep(title: Strings.Keys.stolenQuestion(name), subtitle: Strings.Keys.stolenQuestionNote, back: close, closes: true, busy: keys.busy) {
            picture("iphone.slash", .red)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.stolenDisconnect, busy: keys.busy, destructive: true) { disconnect() }
        }
    }
    private func disconnect() {
        guard let device = session?.keyDevice else { return }
        asking = true
        Task {
            if await keys.disconnectStolen(device: device, name: name) { sessions.load() }
            asking = false
        }
    }

    private var unsure: some View {
        AuthStep(title: Strings.Keys.stolenUnsure, subtitle: Strings.Keys.stolenUnsureNote, back: close, closes: true, busy: keys.busy) {
            picture("exclamationmark.triangle", .orange)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.retry, busy: keys.busy, destructive: true) {
                Task { if await keys.retryDisconnect() { sessions.load() } }
            }
        }
    }

    private var disconnected: some View {
        AuthStep(title: name == Strings.Sessions.device ? Strings.Keys.stolenDisconnectedUnnamed : Strings.Keys.stolenDisconnected(name), subtitle: Strings.Keys.stolenDisconnectedNote, back: close, closes: true) {
            picture("checkmark.shield", accent)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            // Without the server's side of it the device is disconnected, and the rest waits.
            AuthPrimaryButton(title: Strings.Common.next, enabled: keys.replaces) { goesOn = true }
            // «Позже» is the corner ✕.
        }
    }

    // MARK: 3. The sessions

    /// The stolen one may still be listed for a moment.
    private var rest: [AccountSession] {
        let stolen = keys.replacement.map { KeysAPI.hex($0.stolen) }
        return sessions.others.filter { $0.keyDevice == nil || $0.keyDevice != stolen }
    }
    private var old: Bool { rest.contains(where: \.losesDataOnReplacement) && !keys.isPreview }

    private var sessionsStep: some View {
        AuthStep(title: Strings.Keys.stolenSessions, subtitle: rest.isEmpty ? "" : Strings.Keys.stolenSessionsNote, back: { goesOn = false }, busy: sessions.busy || keys.busy) {
            if sessions.sessions == nil {
                if sessions.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                } else {
                    Button(Strings.Common.retry) { sessions.load() }.appButton().frame(maxWidth: .infinity)
                }
            } else if rest.isEmpty {
                Text(Strings.Keys.stolenSessionsNone).foregroundStyle(muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(rest) { session in
                        if session.id != rest.first?.id { Divider().padding(.leading, 16) }
                        row(session)
                    }
                }
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            AuthNotice(text: sessions.notice ?? sessions.error ?? keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.stolenSessionsMine, enabled: sessions.sessions != nil && !old && !sessions.busy && !sessions.refreshing) {
                keys.sessionsChecked()
                keys.saveHistory()
            }
        }
        .onAppear { sessions.setActive(true); sessions.load() }
        .onDisappear { sessions.setActive(false) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in sessions.load() }
        .alert(Strings.Sessions.endNamed(ending?.title ?? ""), isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { session in
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Sessions.end, role: .destructive) { end(session) }
        } message: { _ in Text(Strings.Sessions.endNote) }
    }

    private func row(_ session: AccountSession) -> some View {
        let activity = session.lastUsed.formatted(.relative(presentation: .named).locale(AppLanguage.locale))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).font(.body)
                Text([session.locationTitle, activity].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(muted)
                if session.losesDataOnReplacement && !keys.isPreview {
                    Text(Strings.Keys.stolenSessionOld).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { ending = session } label: {
                if sessions.pending == .session(session.id) { ProgressView() } else { Text(Strings.Sessions.end).font(.subheadline.weight(.medium)) }
            }
            .frame(minWidth: 44, minHeight: 44).disabled(sessions.busy || keys.busy)
            .accessibilityLabel(Strings.Sessions.endNamed(session.title))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
    private func end(_ session: AccountSession) {
        Task {
            // As in «Устройства»: a confirmed device ends with a revocation every app can check.
            if let device = session.keyDevice, !keys.isPreview {
                if await keys.revoke(device: device) { sessions.load() }
            } else { _ = await sessions.endSession(session.id) }
        }
    }

    // MARK: 4. The history

    private var history: some View {
        AuthStep(title: Strings.Keys.stolenSaving, subtitle: Strings.Keys.stolenSavingNote, back: close, closes: true) {
            if let failed = keys.savingFailed {
                AuthNotice(text: failed)
            } else {
                progress(keys.saving)
            }
        } actions: {
            if keys.savingFailed != nil { AuthPrimaryButton(title: Strings.Common.retry) { keys.saveHistory() } }
        }
        // The app was closed meanwhile: it goes on from where it was.
        .onAppear { if keys.saving == nil && keys.savingFailed == nil { keys.saveHistory() } }
    }

    private func progress(_ progress: SealedChats.Progress?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let progress, progress.total > 0 {
                ProgressView(value: Double(min(progress.done, progress.total)), total: Double(progress.total)).tint(accent)
                Text(Strings.Keys.stolenProgress(progress.done, progress.total)).font(.subheadline).foregroundStyle(muted).monospacedDigit()
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    // MARK: 5. The new code

    @ViewBuilder private var codeStep: some View {
        if let code {
            KeysRecoveryCodePages(keys: keys, code: code, back: { self.code = nil }) { await keys.sealForSwitch(code: $0) } done: { self.code = nil }
        } else if entering {
            KeysCodeEntry(action: Strings.Common.continue, back: { keys.clearNotice(); entering = false }, busy: keys.busy, notice: keys.notice,
                          passwords: KeysPasswords.of(keys), clear: { keys.clearNotice() }) { typed in
                if await keys.keepCodeForSwitch(typed) { entering = false }
            }
        } else {
            AuthStep(title: Strings.Keys.stolenCodeTitle, subtitle: codeNote, back: close, closes: true) {
                picture("key.horizontal", accent)
                AuthNotice(text: keys.notice ?? "")
            } actions: {
                AuthPrimaryButton(title: Strings.Keys.recoveryCreate) { code = keys.newRecoveryCode() }
                if keys.currentCodeServes { AuthSecondaryButton(title: Strings.Keys.stolenCodeEnter) { keys.clearNotice(); entering = true } }
                if keys.mayGoWithoutCode { AuthSecondaryButton(title: Strings.Keys.stolenWithoutCode) { keys.goWithoutCode() } }
            }
        }
    }

    private var codeNote: String {
        if keys.currentCodeServes { return Strings.Keys.stolenCodeMade }
        return keys.mayGoWithoutCode ? Strings.Keys.stolenCodeOffer : Strings.Keys.stolenCodeNote
    }

    // MARK: 6. The passwords and the letter

    private var passwordStep: some View {
        AuthStep(title: Strings.Keys.stolenConfirm, subtitle: Strings.Keys.stolenConfirmNote, back: close, closes: true, busy: keys.busy) {
            AuthField(placeholder: Strings.Account.currentPassword, text: $password, focus: $focus, id: .password, kind: .password, content: .password) { focus = .newPassword }
            AuthField(placeholder: Strings.Auth.newPassword, text: $newPassword, focus: $focus, id: .newPassword, kind: .password, content: .newPassword, submit: .go) { start() }
            Text(Strings.Auth.passwordRule).font(.footnote).foregroundStyle(muted).padding(.leading, 4)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.getCode, busy: keys.busy, enabled: ready) { start() }
        }
        .onAppear { focus = .password }
    }
    private var ready: Bool { !password.isEmpty && newPassword.count >= 8 && newPassword != password }
    private func start() {
        guard ready, !keys.busy else { return }
        Task { if await keys.startSwitch(password: password) { sentAt = Date(); letter = "" } }
    }

    private var letterStep: some View {
        AuthStep(title: Strings.Auth.codeTitle, subtitle: Strings.Keys.newKeyCodeSubtitle, back: { keys.cancelReplace() }, busy: keys.busy) {
            if asksAgain {
                AuthField(placeholder: Strings.Auth.newPassword, text: $newPassword, focus: $focus, id: .newPassword, kind: .password, content: .newPassword) { focus = .code }
            }
            AuthCodeBoxes(code: $letter, focus: $focus)
            AuthNotice(text: keys.notice ?? "")
            if !password.isEmpty { AuthResend(sentAt: sentAt, busy: keys.busy) { start() }.padding(.top, 4) }
        } actions: {
            AuthPrimaryButton(title: Strings.Keys.stolenReplace, busy: keys.busy, enabled: letter.count == 6 && newPassword.count >= 8, destructive: true) {
                Task { if await !keys.confirmSwitch(code: letter, password: newPassword) { letter = "" } }
            }
        }
        .onAppear { asksAgain = newPassword.isEmpty }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = asksAgain ? .newPassword : .code }
    }

    // MARK: 7. Done

    private var done: some View {
        AuthStep(title: Strings.Keys.stolenDone, subtitle: moves ? Strings.Keys.stolenDoneMoving : "", back: close, closes: true) {
            if moves { progress(keys.moving) } else { picture("checkmark.shield.fill", .green) }
            if let waiting = keys.moving?.waiting, waiting > 0 { Text(Strings.Keys.stolenDoneWaiting(waiting)).font(.footnote).foregroundStyle(muted) }
            VStack(alignment: .leading, spacing: 14) {
                task("checkmark.shield", Strings.Keys.stolenDoneDevices)
                task("envelope", Strings.Keys.stolenDoneMail)
            }
            .font(.body).padding(.top, 16)
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Common.done, action: close)
        }
    }
    private func task(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).frame(width: 28).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var moves: Bool { keys.replacement != nil && keys.moving.map { $0.done + $0.waiting < $0.total } ?? true }
}
