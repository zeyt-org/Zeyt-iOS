import Network
import SwiftUI

/// The signed-in state of the native app: restores the saved session, signs in and out, and opens the demonstration. Tokens never leave AuthClient.
/// An account is created and opened by email only.
@MainActor final class AppSession: ObservableObject {
    enum Phase: Equatable {
        case loading, welcome, email(EmailScreen)
        /// Signed in, and another account's keys of protected chats are still on this phone: the shell opens once the
        /// person agrees to erase them (`enter`). `sure`: they were found; otherwise the Keychain could not be read.
        case asking(AuthUser, sure: Bool)
        case shell(AuthUser, preview: Bool)
    }
    /// Pairx's own account: sign in with an address and password, create one, or set a new password.
    enum EmailScreen: Equatable { case signIn, signUp, reset, qr }
    /// A letter with a code is on its way to `email`; `state` is what the code confirms.
    /// `signIn`: the code follows the password of an account nobody can approve the sign-in of.
    struct Letter: Equatable { let state, email: String; var signIn = false }
    @Published private(set) var phase: Phase = .loading {
        didSet {
            // Who opens the app next: signed in, or not (the demonstration does not count).
            switch phase {
            case .shell(_, let preview): if !preview { UserDefaults.standard.set(true, forKey: Self.signedInKey) }
            case .welcome, .email: UserDefaults.standard.set(false, forKey: Self.signedInKey)
            case .loading, .asking: break
            }
        }
    }
    private static let signedInKey = "pairx.launch.signed-in.v1"
    /// Every way into an account's shell comes here (a sign-in of any kind, the kept session, seven days that ended), before
    /// its screens are drawn: only its own end-to-end keys stay on the phone, and if another account was opened here last,
    /// its «Файлы» go too; the same account keeps everything (Core's AccountSwitch). Keys that open another account's
    /// protected chats go only once the person has `agreed`: until then nothing is erased and nothing is remembered, so an
    /// app closed on the question asks it again.
    private func enter(_ user: AuthUser, agreed: Bool = false) {
        let previous = KeychainLastAccount.get()
        if case .asks(let sure) = AppKeys.shared.keepOnly(account: user.id, previous: previous, agreed: agreed) {
            phase = .asking(user, sure: sure)
            return
        }
        let decision = AccountSwitch.opening(user.id, previous: previous, preview: false)
        if decision.forget != nil { FilesSetup.forget() }
        if let account = decision.remember { KeychainLastAccount.set(account) }
        phase = .shell(user, preview: false)
    }
    /// Signed in just now, not opened from the kept session: what the account's last session prepared here is not this one's.
    private func signedIn(_ user: AuthUser) {
        KeysStore.newSession(of: user.id)
        enter(user)
    }
    /// «Стереть ключи»: the earlier account's keys go and this one opens.
    func eraseEarlierKeys() {
        guard case .asking(let user, _) = phase, !busy else { return }
        notice = ""
        enter(user, agreed: true)
        // Opened from what was kept, and the server has not answered yet: as `open` does.
        if unconfirmed { Task { await confirm() } }
    }
    /// «Отменить и выйти»: signs out of the account that was opening. Nothing of it was opened here, and what is left of the
    /// earlier one stays as it was. Without a network the question stays, as `logout` leaves the shell.
    func keepEarlierKeys() async {
        guard case .asking = phase, !busy, let client else { return }
        busy = true; notice = ""
        defer { busy = false }
        do { try await client.logout() }
        catch let error as ApiError where error.status == 401 { try? await client.forget() }  // already ended on the server
        catch { notice = Strings.Session.logoutFailed; return }
        // The keys that came with the sign-in were for a shell that did not open.
        KeysStore.signedIn = nil
        guard case .asking = phase else { return }  // refused meanwhile
        unconfirmed = false; stopRetrying()
        letter = nil
        phase = .welcome
    }
    /// What signing out now would do to the protected chats. Nobody signed in, or the demonstration: nothing.
    var signOutLoss: KeysStore.SignOutLoss {
        guard case .shell(let user, preview: false) = phase else { return .nothing }
        return AppKeys.shared.signOutLoss(of: user.id)
    }
    /// The app was left signed in: its launch shows the wave standing still and opens the chats as soon as they are loaded
    /// (the sped-up flight looked silly). The wave's whole drawing is the welcome of someone not signed
    /// in yet. Read once, as the launch begins.
    static let returning = UserDefaults.standard.bool(forKey: signedInKey)
    @Published private(set) var notice = ""
    @Published private(set) var busy = false
    /// «Повторить» on the welcome screen is checking the saved session again.
    @Published private(set) var restoring = false
    @Published private(set) var letter: Letter?
    /// Signing in with approval (SignInFlow): the QR on the sign-in screen, or the wait after the password.
    @Published private(set) var signInFlow: SignInFlow?
    /// «Войти с Face ID» is shown: this iPhone does passkeys (iOS 18) and the service said it signs in with them
    /// (`checkPasskeys`; the last answer is kept between launches).
    @Published private(set) var passkeySignIn = PasskeyDevice.system != nil && PasskeyAvailability().remembered
    private var checkingPasskeys = false
    @Published var theme: String { didSet { UserDefaults.standard.set(theme, forKey: "pairx.theme.v1") } }
    let client: AuthClient?
    private var submitting = false
    private var launched = false
    private var restoreTask: Task<Void, Never>?
    private var unlockObserver: NSObjectProtocol?
    /// After a launch that could not reach the server: tries again on its own (`retryUntilRestored`).
    private var retryTask: Task<Void, Never>?
    private var retryPath: NWPathMonitor?
    private var retryForeground: NSObjectProtocol?

    init() {
        client = AppSession.production(device: AppSession.device())
        // Dark until a theme is chosen in the profile; a choice already made is kept.
        let saved = UserDefaults.standard.string(forKey: "pairx.theme.v1") ?? "dark"
        theme = ["system", "light", "dark"].contains(saved) ? saved : "dark"
        // «Файлы» in a check on the loopback stand (UI/Files/FilesCheck.swift): nothing in the app itself.
        FilesSetup.shared.turnOnForCheck(client: client)
        #if DEBUG
        // `--demo` (a Dev build, Brand.launch): the demonstration at once, as its button on the welcome screen.
        if Brand.launch("--demo") != nil { enterDemo() }
        #endif
        FilesProbe.runForCheck()
        // The server refused the session for good while the app is used: signed out here at once, as at launch.
        if let client {
            Task { [weak self] in
                await client.provesOwner(by: OwnerPrompt())
                await client.onRefused { [weak self] in await self?.refusedWhileUsed() }
            }
        }
    }
    private func refusedWhileUsed() {
        switch phase {
        case .shell(_, preview: false), .asking: forgotten(.sessionRefused)
        default: return  // at launch `restore` signs out itself
        }
    }
    /// Production origin unless the app's Info.plist names another HTTPS origin.
    nonisolated static func production(device: [String: String] = [:]) -> AuthClient? {
        let origin = Bundle.main.object(forInfoDictionaryKey: "PairxAPIURL") as? String ?? Brand.api
        #if DEBUG
        // A development build may talk to a server on this Mac over plain HTTP; nothing else may.
        let development = URLComponents(string: origin)?.host.map { ["127.0.0.1", "localhost", "::1"].contains($0) } ?? false
        #else
        let development = false
        #endif
        // Requests go the way ServerRoute chose (directly or through Cloudflare); AuthClient itself is unchanged and never resends.
        let transport: AuthClient.Transport = { request in try await ServerRoute.shared.send(request, AuthClient.network) }
        return AuthConfig.apiBase(origin, development: development).map {
            AuthClient(base: $0, storage: KeychainTokenStore(), users: KeychainUserStore(), device: device, transport: transport, activity: AppSession.backgroundActivity)
        }
    }
    /// Background time for a refresh in flight: the app put away mid-refresh still receives the new secret and saves it.
    nonisolated static let backgroundActivity: AuthClient.Activity = { name in
        let task = await MainActor.run {
            let box = BackgroundTaskBox()
            box.id = UIApplication.shared.beginBackgroundTask(withName: "zeyt-\(name)") { MainActor.assumeIsolated { box.end() } }
            return box
        }
        return { await MainActor.run { task.end() } }
    }
    /// How this device appears in the account's list of devices. The model, not the owner's device name.
    static func device() -> [String: String] {
        ["platform": "ios", "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         "os_version": "iOS \(UIDevice.current.systemVersion)", "name": DeviceModel.name(DeviceModel.identifier, fallback: UIDevice.current.model)]
    }
    var scheme: ColorScheme? { theme == "dark" ? .dark : theme == "light" ? .light : nil }
    var signedIn: Bool { if case .shell(_, preview: false) = phase { return true }; return false }

    /// The saved session's account opened from what this phone keeps, and the server has not answered for it yet.
    private var unconfirmed = false
    /// The server answered for an account opened without a network: what the screens failed to load is asked for again.
    var onReconnected: (() -> Void)?
    /// Before the first screen is drawn: the account of the saved session opens at once, with the chats kept on this phone,
    /// and the server is asked after (`confirm`). Nothing kept, or the phone not unlocked since it started: `restore`
    /// opens it as before, once the server answers.
    func open() {
        guard case .loading = phase, !unconfirmed, Brand.launch("--session=") == nil, let user = client?.kept else { return }
        unconfirmed = true
        enter(user)
        // Also while the app asks about the earlier keys: a session already refused has no need of the answer.
        Task { await confirm() }
    }
    private var confirming = false
    /// Asks the server whose the session is. A refusal signs out, as everywhere; without an answer the kept chats stay on
    /// the screen and it is asked again (`retryUntilRestored`).
    private func confirm() async {
        guard unconfirmed, !confirming, let client else { return }
        confirming = true
        defer { confirming = false }
        do {
            let user = try await client.me(timeout: AuthClient.restoreTimeout)
            guard unconfirmed, case .shell(let shown, preview: false) = phase else { return }
            unconfirmed = false
            let waited = retryTask != nil
            stopRetrying()
            if user.id != shown.id { enter(user) } else if user != shown { phase = .shell(user, preview: false) }
            if waited, user.id == shown.id { onReconnected?() }
        } catch let error as ApiError where error.status == 401 { refusedWhileUsed() }
        catch {
            guard unconfirmed, case .shell(_, preview: false) = phase else { return }
            retryUntilRestored()
        }
    }

    /// One for the app: the screens draw it, and a call's VoIP push signs in through it before any screen exists.
    static let shared = AppSession()

    /// One restore at a time: the screens' launch and a call's push may both ask, and two refreshes of one rotating token
    /// would sign the person out.
    func restore() async {
        if let restoreTask { return await restoreTask.value }
        let task = Task { await self.restoreOnce() }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    /// The signed-in account for a call's VoIP push that woke the app, restored now if no screen has done it yet. Nil when
    /// nobody is signed in, in the demonstration, or before the phone's first unlock since it started.
    func callAccount() async -> AuthUser? {
        if case .loading = phase { await restore() }
        if case .shell(let user, preview: false) = phase { return user }
        return nil
    }

    /// The session is restored: its shell is open, or waits for the question about the earlier account's keys.
    private var entered: Bool {
        switch phase { case .shell, .asking: return true; default: return false }
    }
    private func restoreOnce() async {
        // Already signed in (a call's push restored it before the screens came): nothing to do again.
        if entered { return }
        // The phone was unlocked only now, or a call's push came before any screen.
        open()
        if entered { return }
        // The session usually restores in a fraction of a second; the launch animation still plays once. Trying again
        // from the welcome screen stays there with a spinner in the button instead of replaying the launch.
        let started = Date(), first = !launched
        guard first || !restoring else { return }
        if first { await FilesSetup.signInForCheck() }
        launched = true
        if first { phase = .loading; notice = "" } else { restoring = true }
        defer { restoring = false }
        var account: AuthUser?, failure = "", signedOut = false
        if let client {
            do {
                account = try await client.restore()
                signedOut = account == nil
            }
            catch is KeychainLocked {
                // Before the phone's first unlock the token cannot be read: not signed out, so no welcome screen and no
                // «не удалось»; the launch waits and reads it again once the phone is unlocked.
                waitForUnlock()
                return
            }
            catch { failure = Strings.Session.restoreFailed }
        }
        // Not signed out, only not reached: try again on its own while the launch screen says so.
        if failure.isEmpty { stopRetrying() } else { retryUntilRestored() }
        // The wave's whole drawing on screen for a first launch; signed in, nothing is waited for.
        let rest = (Self.returning ? 0 : 2.1) - Date().timeIntervalSince(started)
        // A push woke the app in the background: nobody sees the launch animation, and a call is waiting.
        if first, rest > 0, !UIAccessibility.isReduceMotionEnabled, UIApplication.shared.applicationState != .background {
            try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000))
        }
        // No session, or the server refused it (a revoked device, another sign-in ended it): the same as signing out here —
        // what this phone holds of the account goes before anyone signs in again, or the next account would
        // find «Файлы» still on the last one's storage.
        if signedOut {
            forgotten(.sessionRefused)
            // Not signed in, and a seven-day sign-in waits: its screen, which signs in on the day.
            if let client, let waiting = KeychainSignInWait.load() {
                signInFlow = SignInFlow.resume(client: client, waiting: waiting, keep: KeychainSignInWait.save) { [weak self] in self?.approved($0) }
                phase = .email(.signIn)
            }
            return
        }
        notice = failure
        if let account { enter(account) } else { phase = .welcome }
    }

    /// Tries the saved session again after a launch the server did not answer (the welcome screen says so, or the kept chats
    /// are shown): when the network comes back, when the app comes back to the screen,
    /// and every so often while it is on the screen (5 s doubling to a minute). «Повторить» still works meanwhile; one restore
    /// runs at a time (`restore`). Presenting the same secret again is safe: the server takes a lost reply as a retry.
    private func retryUntilRestored() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            var delay: UInt64 = 5
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if UIApplication.shared.applicationState == .active { await self.retryNow() }
                delay = min(delay * 2, 60)
            }
        }
        let monitor = NWPathMonitor(), seen = PathSeen()
        monitor.pathUpdateHandler = { path in
            // Only the network coming back counts, not the first report of the path as it is. The handler runs on one queue.
            if seen.cameBack(path.status == .satisfied) { Task { @MainActor [weak self] in await self?.retryNow() } }
        }
        monitor.start(queue: DispatchQueue(label: "org.zeyt.session-retry"))
        retryPath = monitor
        retryForeground = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.retryNow() }
        }
    }
    private func retryNow() async {
        switch phase {
        case .welcome where !notice.isEmpty: await restore()
        case .shell(_, preview: false) where unconfirmed: await confirm()
        case .loading: return  // the failed launch is still finishing its animation
        default: stopRetrying()
        }
    }
    private func stopRetrying() {
        retryTask?.cancel(); retryTask = nil
        retryPath?.cancel(); retryPath = nil
        if let retryForeground { NotificationCenter.default.removeObserver(retryForeground) }
        retryForeground = nil
    }

    private func waitForUnlock() {
        guard unlockObserver == nil else { return }
        unlockObserver = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.unlockObserver { NotificationCenter.default.removeObserver(observer) }
                self.unlockObserver = nil
                Task { await self.restore() }
            }
        }
    }
    func openEmail(_ screen: EmailScreen) { guard client != nil, notice.isEmpty || phase != .welcome else { return }; letter = nil; notice = ""; phase = .email(screen) }
    func back() {
        guard !busy else { return }
        notice = ""
        if let signInFlow {
            signInFlow.cancel(); self.signInFlow = nil
            if case .email(.signIn) = phase { return }
            phase = .welcome
            return
        }
        if letter != nil { letter = nil } else { phase = .welcome }
    }
    /// «Войти с другого устройства»: the QR on the sign-in screen, which a phone of the account scans.
    func openQRSignIn() {
        guard let client else { return }
        signInFlow?.cancel()
        letter = nil; notice = ""
        signInFlow = SignInFlow.qr(client: client, keep: KeychainSignInWait.save) { [weak self] in self?.approved($0) }
        phase = .email(.qr)
    }
    /// From the QR to the address and password.
    func qrToEmail() {
        signInFlow?.cancel(); signInFlow = nil
        notice = ""
        phase = .email(.signIn)
    }
    /// A device of the account approved this one (or the recovery code, or the seven days): signed in, and the keys that
    /// came with it are installed by the account's KeysStore at once.
    private func approved(_ user: AuthUser) {
        signInFlow = nil; letter = nil; notice = ""
        signedIn(user)
    }
    func enterDemo() { letter = nil; notice = ""; phase = .shell(AuthUser(id: "preview", fullName: DemoText.selfName), preview: true) }
    /// The account's name changed while signed in.
    func renamed(_ name: String) {
        guard case .shell(let user, let preview) = phase, user.fullName != name else { return }
        let named = AuthUser(id: user.id, fullName: name)
        phase = .shell(named, preview: preview)
        if !preview, let client { Task { await client.renamed(named) } }
    }
    /// The password is used for this request only and is never stored.
    func signIn(email: String, password: String) async {
        guard let client else { return }
        // The App Store review credentials open the demonstration and are never sent anywhere.
        if ReviewAccess.matches(login: email, password: password) { enterDemo(); return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        await run {
            // The key request goes with the password: when the account has a confirmed device, it approves by scanning
            // this device's QR, and the sign-in and the keys come in one step.
            let offer = try SignInFlow.Offer.make(now: Date())
            switch try await client.login(email: email, password: password, link: offer.link, confirm: true) {
            case .user(let user): self.signedIn(user)
            case .code(let state): self.letter = Letter(state: state, email: email, signIn: true)
            case .approval(let waiting):
                self.signInFlow = SignInFlow.password(client: client, email: email, offer: offer, waiting: waiting, keep: KeychainSignInWait.save) { [weak self] in
                    self?.approved($0)
                }
            }
        }
    }
    /// The sign-in screen appeared: whether the service signs in with passkeys now. Any failure hides the link.
    func checkPasskeys() {
        guard let client, PasskeyDevice.system != nil, !checkingPasskeys else { return }
        checkingPasskeys = true
        Task {
            let available = await PasskeyAvailability().ask(client)
            checkingPasskeys = false
            if passkeySignIn != available { passkeySignIn = available }
        }
    }
    /// The code from the letter that followed the password.
    func confirmSignIn(code: String) async {
        guard let client, let letter, letter.signIn else { return }
        await run {
            let user = try await client.confirmPassword(state: letter.state, code: code.filter(\.isNumber))
            self.letter = nil; self.signedIn(user)
        }
    }
    /// «Войти с Face ID» on the sign-in screen: a passkey of the
    /// domain opens the account and its keys with no address typed. A closed sheet says nothing.
    func signInWithPasskey() async {
        guard let client, let system = PasskeyDevice.system else { return }
        await run {
            do { self.approved(try await PasskeySignIn.run(client: client, system: system)) }
            catch PasskeyFailure.cancelled {}
            catch let error as ApiError { throw error }
            catch { throw ApiError(message: Passkey.message(error), status: 0) }
        }
    }
    /// Sends the code; `confirmSignUp` creates the account. Sending again starts over with a new code.
    func startSignUp(name: String, email: String, password: String) async {
        guard let client else { return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        await run { self.letter = Letter(state: try await client.startRegistration(name: name.trimmingCharacters(in: .whitespacesAndNewlines), email: email, password: password,
                                                                                accepted: AuthClient.currentLegalEdition), email: email) }
    }
    func confirmSignUp(code: String) async {
        guard let client, let letter else { return }
        await run {
            let user = try await client.confirmRegistration(state: letter.state, code: code.filter(\.isNumber))
            self.letter = nil; self.signedIn(user)
        }
    }
    func startReset(email: String) async {
        guard let client else { return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        await run { self.letter = Letter(state: try await client.startReset(email: email), email: email) }
    }
    func confirmReset(code: String, password: String) async {
        guard let client, let letter else { return }
        await run {
            let user = try await client.confirmReset(state: letter.state, code: code.filter(\.isNumber), password: password)
            self.letter = nil; self.signedIn(user)
        }
    }
    private func run(_ work: @escaping () async throws -> Void) async {
        guard !submitting else { return }
        submitting = true; busy = true; notice = ""
        defer { submitting = false; busy = false }
        do { try await work() } catch { notice = (error as? ApiError)?.message ?? Strings.Session.signInFailed }
    }
    /// The account was deleted and the local session already dropped.
    /// What this phone holds of the account goes (AccountSwitch.SignOut says whether its end-to-end keys go too).
    func forgotten(_ why: AccountSwitch.SignOut = .accountDeleted) {
        unconfirmed = false; stopRetrying()
        signInFlow?.cancel(); signInFlow = nil
        AppKeys.shared.signedOut(keepingKeys: why.keepsKeys)
        DocAccount.signedOut()
        AvatarColors.shared.forget()
        AppNotifications.shared.clearReminders()
        AppNotifications.shared.signedOut()
        AppLinks.shared.clearPending()
        BrowserRuntime.shared.forgetAllLocalData()
        ChatPushShared.setProtectedChats([])
        ShareInbox.clear()
        FilesSetup.forget()
        letter = nil; notice = ""; phase = .welcome
    }
    func logout() async {
        guard case .shell(let user, let preview) = phase, !busy else { return }
        if preview {
            AppKeys.shared.signedOut()
            DocAccount.signedOut()
            AvatarColors.shared.forget()
            AppLinks.shared.clearPending()
            BrowserRuntime.shared.forgetAllLocalData()
            phase = .welcome
            return
        }
        guard let client else { return }
        busy = true; notice = ""
        defer { busy = false }
        do {
            try await client.logout()
            unconfirmed = false; stopRetrying()
            AppKeys.shared.signedOut()
            DocAccount.signedOut()
            AvatarColors.shared.forget()
            AppNotifications.shared.clearReminders()
            AppNotifications.shared.signedOut()
            AppLinks.shared.clearPending()
            BrowserRuntime.shared.forgetAllLocalData()
            ChatPushShared.setProtectedChats([])
            ShareInbox.clear()
            FilesSetup.forget()
            // The chats read here go from the phone; what was written and not sent stays.
            ChatRuntime.shared.reset(account: user.id)
            LocalData.signOut(account: user.id, history: FileHistoryStorage(directory: LocalData.directory),
                              documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
            StickerImages.clear()
            StickerVideos.clear()
            phase = .welcome
        }
        catch { notice = Strings.Session.logoutFailed }
    }
}

/// One background task for AuthClient's refresh: ended once, by the refresh or by iOS taking the time back.
@MainActor private final class BackgroundTaskBox {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Whether the network just came back, from the path monitor's reports on its one queue.
private final class PathSeen: @unchecked Sendable {
    private var satisfied: Bool?
    func cameBack(_ now: Bool) -> Bool {
        defer { satisfied = now }
        return satisfied == false && now
    }
}
