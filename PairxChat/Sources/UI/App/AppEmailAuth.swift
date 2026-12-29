import SwiftUI

/// Pairx's own account, one question per screen: sign in; create an account (name → address and password → code);
/// set a new password (address → code and the new password).
struct AppEmailAuth: View {
    @ObservedObject var session: AppSession
    let screen: AppSession.EmailScreen
    @State private var signUpStep = SignUpStep.name
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    /// The password typed again on sign-up, so a slip of the finger does not lock the account at once.
    @State private var repeated = ""
    @State private var code = ""
    @State private var accepted = false
    @State private var sentAt = Date()
    @State private var reading: String?
    /// Which way the steps slide: on, as a push, or back.
    @State private var forward = true
    @FocusState private var focus: AuthFocus?
    private enum SignUpStep { case name, credentials }
    private static let slide = Animation.spring(response: 0.42, dampingFraction: 0.9)
    /// The step on screen, for the slide between steps.
    private var stepKey: String {
        session.signInFlow != nil ? "approval" : session.letter != nil ? "code" : screen == .signUp ? "signUp-\(signUpStep)" : "\(screen)"
    }
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailValid: Bool { AuthEmail.looksValid(email) }
    private var passwordValid: Bool { (8...128).contains(password.count) }
    private var passwordRepeated: Bool { repeated == password }
    /// Said once the second one is typed out, not while it is still being typed.
    private var passwordsDiffer: Bool { !repeated.isEmpty && repeated.count >= password.count && !passwordRepeated }

    var body: some View {
        // Steps slide in from the edge and out to the other one.
        ZStack {
            step.id(stepKey)
                .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading), removal: .move(edge: forward ? .leading : .trailing)))
        }
        .animation(Self.slide, value: stepKey)
        .sheet(item: Binding(get: { reading.map(LegalChoice.init) }, set: { reading = $0?.id })) { AppLegal(kind: $0.id) }
        .onChange(of: session.letter) { next in
            code = ""
            if next != nil { sentAt = Date(); focus = .code }
        }
    }

    @ViewBuilder private var step: some View {
        // Signing in with approval: the QR, or the wait after the password (AppSignIn.swift).
        if let flow = session.signInFlow { AppSignInFlowView(session: session, flow: flow) }
        else if let letter = session.letter { codeStep(letter) }
        else {
            switch screen {
            case .signIn: signIn
            case .signUp: if signUpStep == .name { nameStep } else { credentialsStep }
            case .reset: resetStep
            case .qr: EmptyView()
            }
        }
    }
    /// Moves to another step. When the direction turns, the step on screen takes it first, so it leaves the right way.
    private func go(forward: Bool, _ change: @escaping () -> Void) {
        guard self.forward != forward else { change(); return }
        self.forward = forward
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { change() }
    }

    // MARK: Sign in
    private var signIn: some View {
        AuthStep(title: Strings.Auth.signInTitle, subtitle: Strings.Auth.signInSubtitle, back: { session.back() }, busy: session.busy) {
            AuthField(placeholder: Strings.Auth.email, text: $email, focus: $focus, id: .email, kind: .email, content: .username) { focus = .password }
            AuthField(placeholder: Strings.Auth.password, text: $password, focus: $focus, id: .password, kind: .password, content: .password, submit: .go) { submitSignIn() }
            // A passkey of the account opens it with no address typed (iOS 18; Core/Keys/Passkeys.swift). Beside «Забыли
            // пароль?», and above it when the two do not fit in a line (large text).
            let forgot = AuthLink(title: Strings.Auth.forgotPassword) { go(forward: true) { session.openEmail(.reset) } }
            if session.passkeySignIn {
                let passkey = AuthPasskeyButton(busy: session.busy) { focus = nil; Task { await session.signInWithPasskey() } }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { passkey; Spacer(minLength: 12); forgot }
                    VStack(alignment: .leading, spacing: 12) { passkey; forgot }
                }.padding(.horizontal, 4)
            } else {
                HStack { Spacer(); forgot }
            }
            AuthNotice(text: session.notice)
        } actions: {
            // The address is checked by the server: the App Store review login is not one.
            AuthPrimaryButton(title: Strings.Auth.signInButton, busy: session.busy, enabled: !trimmedEmail.isEmpty && !password.isEmpty) { submitSignIn() }
            HStack(spacing: 4) {
                Text(Strings.Auth.noAccount).foregroundStyle(muted)
                AuthLink(title: Strings.Auth.create) { go(forward: true) { session.openEmail(.signUp) } }
            }.font(.subheadline)
        }
        .onAppear { if focus == nil { focus = .email }; session.checkPasskeys() }
    }
    private func submitSignIn() {
        guard !trimmedEmail.isEmpty, !password.isEmpty, !session.busy else { return }
        focus = nil
        let secret = password
        Task { await session.signIn(email: email, password: secret) }
    }

    // MARK: Sign up
    private var nameStep: some View {
        AuthStep(title: Strings.Auth.nameTitle, subtitle: Strings.Auth.nameSubtitle, back: { session.back() }, busy: session.busy) {
            AuthField(placeholder: Strings.Auth.namePlaceholder, text: $name, focus: $focus, id: .name, content: .name, submit: .next) { nextFromName() }
                .onChange(of: name) { value in if value.count > 64 { name = String(value.prefix(64)) } }
        } actions: {
            AuthPrimaryButton(title: Strings.Common.next, enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty) { nextFromName() }
            HStack(spacing: 4) {
                Text(Strings.Auth.haveAccount).foregroundStyle(muted)
                AuthLink(title: Strings.Auth.signInLink) { go(forward: true) { session.openEmail(.signIn) } }
            }.font(.subheadline)
        }
        .onAppear { focus = .name }
    }
    private func nextFromName() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        go(forward: true) { signUpStep = .credentials; focus = .email }
    }
    private var credentialsStep: some View {
        AuthStep(title: Strings.Auth.credentialsTitle, subtitle: Strings.Auth.credentialsSubtitle,
                 back: { go(forward: false) { signUpStep = .name; focus = .name } }, busy: session.busy) {
            AuthField(placeholder: Strings.Auth.email, text: $email, focus: $focus, id: .email, kind: .email, content: .username) { focus = .password }
            AuthField(placeholder: Strings.Auth.password, text: $password, focus: $focus, id: .password, kind: .password, content: .newPassword) { focus = .newPassword }
            // Both fields are new passwords: the keyboard's strong password fills them together.
            AuthField(placeholder: Strings.Auth.repeatPassword, text: $repeated, focus: $focus, id: .newPassword, kind: .password, content: .newPassword, submit: .go) { submitSignUp() }
            Text(passwordsDiffer ? Strings.Auth.passwordsDiffer : Strings.Auth.passwordRule)
                .font(.footnote).foregroundStyle(passwordsDiffer ? Color.red : muted).padding(.leading, 4)
            AuthConsent(accepted: $accepted) { reading = $0 }
            AuthNotice(text: session.notice)
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.getCode, busy: session.busy, enabled: emailValid && passwordValid && passwordRepeated && accepted) { submitSignUp() }
        }
    }
    private func submitSignUp() {
        guard emailValid, passwordValid, accepted, !session.busy else { return }
        guard passwordRepeated else { focus = .newPassword; return }
        focus = nil
        forward = true
        let secret = password
        Task { await session.startSignUp(name: name, email: email, password: secret) }
    }

    // MARK: Password reset
    private var resetStep: some View {
        AuthStep(title: Strings.Auth.resetTitle, subtitle: Strings.Auth.resetSubtitle,
                 back: { go(forward: false) { session.openEmail(.signIn) } }, busy: session.busy) {
            AuthField(placeholder: Strings.Auth.email, text: $email, focus: $focus, id: .email, kind: .email, content: .username, submit: .go) { submitReset() }
            AuthNotice(text: session.notice)
        } actions: {
            AuthPrimaryButton(title: Strings.Auth.getCode, busy: session.busy, enabled: emailValid) { submitReset() }
        }
        .onAppear { focus = .email }
    }
    private func submitReset() {
        guard emailValid, !session.busy else { return }
        focus = nil
        forward = true
        Task { await session.startReset(email: email) }
    }

    // MARK: The code from the letter
    private func codeStep(_ letter: AppSession.Letter) -> some View {
        let reset = screen == .reset && !letter.signIn
        let ready = code.count == 6 && (!reset || passwordValid)
        return AuthStep(title: reset ? Strings.Auth.codeResetTitle : Strings.Auth.codeTitle,
                        subtitle: Strings.Auth.codeSent(letter.email),
                        back: { go(forward: false) { session.back() } }, busy: session.busy) {
            AuthCodeBoxes(code: $code, focus: $focus)
            if reset {
                AuthField(placeholder: Strings.Auth.newPassword, text: $password, focus: $focus, id: .password, kind: .password, content: .newPassword, submit: .go) { submitCode() }
                    .padding(.top, 8)
                Text(Strings.Auth.passwordRule).font(.footnote).foregroundStyle(muted).padding(.leading, 4)
            }
            AuthNotice(text: session.notice)
            AuthResend(sentAt: sentAt, busy: session.busy) { resend() }.padding(.top, 4)
        } actions: {
            AuthPrimaryButton(title: reset ? Strings.Auth.codeSaveAndSignIn : Strings.Auth.codeConfirm, busy: session.busy, enabled: ready) { submitCode() }
        }
        .onChange(of: code) { value in
            // Sign-up needs nothing else: six digits confirm at once.
            if !reset, value.count == 6, !session.busy { submitCode() }
        }
        // A field inserted with the screen takes the keyboard only once it is on screen.
        .task { try? await Task.sleep(nanoseconds: 350_000_000); focus = .code }
    }
    private func submitCode() {
        guard code.count == 6, !session.busy else { return }
        let signingIn = session.letter?.signIn == true
        let reset = screen == .reset && !signingIn
        if reset, !passwordValid { focus = .password; return }
        let (entered, secret) = (code, password)
        Task {
            if signingIn { await session.confirmSignIn(code: entered) }
            else if reset { await session.confirmReset(code: entered, password: secret) } else {
                await session.confirmSignUp(code: entered)
                // A new account is asked for a username until it has one (AppUsernamePrompt.swift).
                switch session.phase {
                case .shell(let user, _), .asking(let user, _): UsernamePrompt.require(user.id)
                default: break
                }
            }
            // A refused code is cleared for the next try.
            if session.letter != nil, !session.notice.isEmpty { code = ""; focus = .code }
        }
    }
    private func resend() {
        let secret = password
        Task {
            // The password again sends the letter again.
            if session.letter?.signIn == true { await session.signIn(email: email, password: secret) }
            else if screen == .reset { await session.startReset(email: email) } else { await session.startSignUp(name: name, email: email, password: secret) }
        }
    }
}
