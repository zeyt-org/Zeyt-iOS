import SwiftUI

/// Signing in with approval (SignInFlow), one step per screen like
/// the rest of sign-in: the QR a phone of the account scans, the code from the approving device after the password, and
/// the ways without another device — the recovery code, or a letter's code and seven days.
struct AppSignInFlowView: View {
    @ObservedObject var session: AppSession
    @ObservedObject var flow: SignInFlow
    @State private var code = ""
    /// The 6 digits from the approving device.
    @State private var approvalCode = ""
    @FocusState private var focus: AuthFocus?
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        content
    }
    /// The system's passkeys, when the account has one, this iPhone does them and the service signs in with them.
    private var passkeys: PasskeySystem? { flow.passkeyOffered && session.passkeySignIn ? PasskeyDevice.system : nil }

    @ViewBuilder private var content: some View {
        switch flow.stage {
        case .starting:
            AuthStep(title: flow.mode == .qr ? Strings.Auth.qrTitle : Strings.Auth.approvalTitle, subtitle: "", back: { session.back() }, busy: false) {
                ProgressView().frame(maxWidth: .infinity, minHeight: 280)
            } actions: { EmptyView() }
        case .showing(let qr):
            if flow.mode == .qr { qrStep(qr) } else { waitingStep(qr) }
        case .code(let sent): codeStep(sent)
        case .recovery: recoveryStep
        case .waitIntro: waitIntroStep
        case .waitCode: waitCodeStep
        case .waitingDays(let until): waitingDaysStep(until)
        case .denied:
            ended(Strings.Auth.approvalDeniedTitle, Strings.Auth.approvalDeniedNote, icon: "xmark.shield.fill", tint: .red)
        case .expired:
            ended(Strings.Auth.approvalTitle, Strings.Auth.approvalExpired, icon: "clock.badge.xmark", tint: muted)
        case .failed(let message):
            AuthStep(title: flow.mode == .qr ? Strings.Auth.qrTitle : Strings.Auth.approvalTitle, subtitle: "", back: { session.back() }) {
                AuthNotice(text: message)
            } actions: {
                AuthPrimaryButton(title: Strings.Common.retry) { if flow.mode == .qr { session.openQRSignIn() } else { session.back() } }
            }
        }
    }

    /// The code, black on white whatever the theme, in the middle of the screen.
    private func qrCode(_ text: String) -> some View { AuthQRCard(text: text) }

    // MARK: The QR on the sign-in screen

    private func qrStep(_ qr: String) -> some View {
        AuthStep(title: Strings.Auth.qrTitle, subtitle: "", back: { session.back() }) {
            qrCode(qr)
            VStack(alignment: .leading, spacing: 14) {
                step(1, Strings.Auth.qrStepOpen)
                step(2, Strings.Auth.qrStepGo)
                step(3, Strings.Auth.qrStepPoint)
            }.padding(.top, 12)
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            AuthSecondaryButton(title: Strings.Auth.qrEmail) { session.qrToEmail() }
        }
    }
    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Color(uiColor: .pairxAccent))
                .frame(width: 24, height: 24).background(Color(uiColor: .pairxSurface), in: Circle())
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    // MARK: After the password

    /// The 6 digits the approving device shows, in the boxes the letter's code uses.
    private func codeStep(_ sent: Bool) -> some View {
        AuthStep(title: Strings.Auth.approvalTitle, subtitle: Strings.Auth.approvalCodeNote, back: { session.back() }, busy: flow.busy) {
            AuthCodeBoxes(code: $approvalCode, focus: $focus).disabled(sent)
            if sent {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(Strings.Auth.approvalCodeChecking).font(.subheadline).foregroundStyle(muted)
                }.frame(maxWidth: .infinity).padding(.top, 4)
            }
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            otherWays(qr: true)
        }
        .onAppear { session.checkPasskeys() }
        .onChange(of: approvalCode) { value in if value.count == SignInFlow.codeDigits, !flow.busy, !sent { submitApprovalCode() } }
        // A code that did not match: the boxes empty for the new one.
        .onChange(of: sent) { now in if !now { approvalCode = ""; focus = .code } }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
    }
    private func submitApprovalCode() {
        let typed = approvalCode
        Task { if await !flow.enterCode(typed) { approvalCode = ""; focus = .code } }
    }

    /// For a phone with an older build, which scans: the QR chosen from the other ways.
    private func waitingStep(_ qr: String) -> some View {
        AuthStep(title: Strings.Auth.approvalTitle, subtitle: Strings.Auth.approvalQrNote, back: { flow.backToCode() }, busy: flow.busy) {
            qrCode(qr).padding(.top, 8)
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            otherWays(qr: false)
        }
    }

    /// The ways without another device, in one glass menu instead of a dialog over the code.
    private func otherWays(qr: Bool) -> some View {
        AuthOtherWays(title: Strings.Keys.otherWays) {
            // The account's passkey, above the recovery code.
            if let passkeys {
                Button(Strings.Passkey.signIn(PasskeyDevice.biometry), systemImage: PasskeyDevice.biometry == "Touch ID" ? "touchid" : "faceid") {
                    Task { await flow.signInWithPasskey(passkeys) }
                }
            }
            if flow.recoveryOffered {
                Button(Strings.Auth.approvalUseRecovery, systemImage: "key") { flow.chooseRecovery() }
            } else {
                // Said rather than left out: without it the person looks for a place to type the code.
                Button(Strings.Keys.noRecoveryCodeMade, systemImage: "key") {}.disabled(true)
            }
            Button(Strings.Auth.approvalUseWait, systemImage: "hourglass") { flow.chooseWait() }
            if qr { Button(Strings.Auth.approvalUseQr, systemImage: "qrcode") { flow.chooseQR() } }
        }
    }

    private var recoveryStep: some View {
        KeysCodeEntry(action: Strings.Auth.approvalSignIn, back: { flow.backToCode() }, busy: flow.busy, progress: Strings.Keys.restoring, notice: flow.notice,
                      clear: { flow.clearNotice() }) { code in await flow.recover(code: code) }
    }

    private var waitIntroStep: some View {
        AuthStep(title: Strings.Auth.approvalWaitTitle, subtitle: Strings.KeepAccess.waitNote(WaitDay.day(flow.waitWouldEnd)), back: { flow.backToCode() }, busy: flow.busy) {
            KeysLossList()
            found(Strings.KeepAccess.waitFound)
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.approvalGetCode, busy: flow.busy) { Task { await flow.startWait() } }
        }
    }

    private var waitCodeStep: some View {
        AuthStep(title: Strings.Auth.codeTitle, subtitle: flow.email.map { Strings.Auth.codeSent($0) } ?? "", back: { flow.backToCode() }, busy: flow.busy) {
            AuthCodeBoxes(code: $code, focus: $focus)
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.codeConfirm, busy: flow.busy, enabled: code.count == 6) { submitCode() }
        }
        .onChange(of: code) { value in if value.count == 6, !flow.busy { submitCode() } }
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
    }
    private func submitCode() {
        guard code.count == 6, !flow.busy else { return }
        let entered = code
        Task { if await !flow.confirmWait(code: entered) { code = ""; focus = .code } }
    }

    private func waitingDaysStep(_ until: Date) -> some View {
        AuthStep(title: Strings.Auth.approvalWaitingTitle, subtitle: Strings.KeepAccess.waitingNote(WaitDay.moment(until)), back: nil) {
            KeysLossList()
            found(Strings.KeepAccess.waitingFound)
            AuthNotice(text: flow.notice ?? "")
        } actions: {
            // On glass: as bare words it lay on the list with larger text.
            AuthSecondaryButton(title: Strings.Auth.approvalCancel, destructive: true) { session.back() }
        }
    }

    /// The way out of the seven days: anything that signs in at once.
    private func found(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 12)
    }

    private func ended(_ title: String, _ note: String, icon: String, tint: Color) -> some View {
        AuthStep(title: title, subtitle: note, back: { session.back() }) {
            Image(systemName: icon).font(.system(size: 56)).foregroundStyle(tint).frame(maxWidth: .infinity).padding(.top, 24).accessibilityHidden(true)
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.approvalAgain) { session.back() }
        }
    }
}
