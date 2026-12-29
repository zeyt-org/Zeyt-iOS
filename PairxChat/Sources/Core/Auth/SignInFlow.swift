import Combine
import Foundation
import ZeytCrypto

/// A new device signing in with approval (owner): one
/// action opens the account and the protected chats. The device makes its key request before it has a session. On the
/// sign-in screen it shows it as a QR a phone of the account scans. After the password the account's devices show «Новый
/// вход», and the one that approves shows 6 digits that are typed here: both run SPAKE2 on them and
/// this device's QR reaches that one sealed with the key they agree on — the scan, without a camera. This one hears the
/// answer and signs in with the sealed keys. Without another device: the recovery code at once, or a code from the letter
/// and seven days.
@MainActor final class SignInFlow: ObservableObject {
    enum Mode: Equatable { case qr, password }
    enum Stage: Equatable {
        case starting
        /// The QR to scan: on the sign-in screen, or after the password for a device of an older build, which scans.
        case showing(qr: String)
        /// After the password: the 6 digits the approving device shows are typed here. `sent`: they went, and the other
        /// device checks them.
        case code(sent: Bool)
        /// The recovery code is being typed.
        case recovery
        /// «Войти через 7 дней», before the letter.
        case waitIntro
        /// The letter's code is being typed.
        case waitCode(state: String)
        case waitingDays(until: Date)
        case denied, expired
        case failed(String)
    }
    /// The device's key request: its signer and id go into the device's database once the keys come.
    struct Offer {
        let offer: LinkOffer
        let signer: MlsSigner
        let deviceID: Data
        var waiting: SignInWaiting?
        var shownAt: Date
        @MainActor static func make(now: Date) throws -> Offer {
            let signer = try MlsSigner.generate()
            let deviceID = KeysStore.random(16)
            return Offer(offer: try LinkOffer(deviceId: deviceID, signatureKey: try signer.publicKey(), kind: .full), signer: signer,
                         deviceID: deviceID, waiting: nil, shownAt: now)
        }
        var link: (id: Data, request: Data) { (offer.linkId(), offer.request()) }
    }
    /// The sign-in QR changes this often (the relay keeps each for two minutes).
    static let qrLifetime: TimeInterval = 60
    static let pollEvery: TimeInterval = 2
    /// While the seven days go on, the service is asked rarely.
    static let pollDaysEvery: TimeInterval = 60
    /// How long a sign-in without another device waits (`WAIT`).
    static let waitLength: TimeInterval = 7 * 86_400
    /// When the wait would end if it began now: «Вход через 7 дней» names the day before the letter is asked for. The
    /// service's own day replaces it once the wait begins.
    var waitWouldEnd: Date { now().addingTimeInterval(Self.waitLength) }
    /// The approving device shows this many digits.
    static let codeDigits = 6

    @Published private(set) var stage: Stage = .starting
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    let mode: Mode
    /// The address the password was typed for: the letter's code goes there.
    let email: String?
    /// Whether the account has a recovery code: then «Ввести код восстановления» is offered.
    var recoveryOffered: Bool { current?.waiting?.recovery == true || resumed?.recovery == true }
    /// Whether the account has a passkey: then «Войти с Face ID» is offered, above the recovery code.
    var passkeyOffered: Bool { current?.waiting?.passkey == true || resumed?.passkey == true }

    private let client: AuthClient
    private let signedIn: @MainActor (AuthUser) -> Void
    /// Keeps a seven-day wait across launches (the keychain in the app); nil forgets it.
    private let keep: (SignInWaiting?) -> Void
    private var current: Offer?
    /// The QR shown before the current one: scanned just as it changed, it is still asked about until it expires.
    private var previous: Offer?
    /// A seven-day wait from an earlier launch: nothing to unseal comes, so no offer is needed.
    private var resumed: SignInWaiting?
    private var task: Task<Void, Never>?
    /// The code round this device answered: a later one means its code did not match.
    private var answered: Int?
    /// The notice is the network's, which a later answer clears.
    private var networkNotice = false
    var now: () -> Date = { Date() }
    var pause: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    private init(mode: Mode, client: AuthClient, email: String?, keep: @escaping (SignInWaiting?) -> Void, signedIn: @escaping @MainActor (AuthUser) -> Void) {
        self.mode = mode; self.client = client; self.email = email; self.keep = keep; self.signedIn = signedIn
    }
    /// The QR on the sign-in screen.
    static func qr(client: AuthClient, keep: @escaping (SignInWaiting?) -> Void = { _ in }, signedIn: @escaping @MainActor (AuthUser) -> Void) -> SignInFlow {
        let flow = SignInFlow(mode: .qr, client: client, email: nil, keep: keep, signedIn: signedIn)
        flow.run()
        return flow
    }
    /// After the password: the account's devices are asked.
    static func password(client: AuthClient, email: String, offer: Offer, waiting: SignInWaiting, keep: @escaping (SignInWaiting?) -> Void,
                         signedIn: @escaping @MainActor (AuthUser) -> Void) -> SignInFlow {
        let flow = SignInFlow(mode: .password, client: client, email: email, keep: keep, signedIn: signedIn)
        var offer = offer
        offer.waiting = waiting
        flow.current = offer
        flow.stage = .code(sent: false)
        flow.run()
        return flow
    }
    /// A seven-day wait begun before this launch.
    static func resume(client: AuthClient, waiting: SignInWaiting, keep: @escaping (SignInWaiting?) -> Void,
                       signedIn: @escaping @MainActor (AuthUser) -> Void) -> SignInFlow {
        let flow = SignInFlow(mode: .password, client: client, email: nil, keep: keep, signedIn: signedIn)
        flow.resumed = waiting
        flow.stage = .waitingDays(until: waiting.expires)
        flow.run()
        return flow
    }

    #if DEBUG
    /// A step drawn as it is, asking nobody: the checks of a computer's screens (the Mac's `--entry=wait`).
    static func shown(_ stage: Stage, client: AuthClient) -> SignInFlow {
        let flow = SignInFlow(mode: .password, client: client, email: "demo@example.com", keep: { _ in }, signedIn: { _ in })
        flow.stage = stage
        return flow
    }
    #endif

    /// Stops asking: the person went back. A seven-day wait is forgotten here; the account's devices still see it.
    func cancel() {
        task?.cancel(); task = nil
        if case .waitingDays = stage { keep(nil) }
    }
    func clearNotice() { notice = nil }

    private func run() {
        task?.cancel()
        task = Task { [weak self] in await self?.loop() }
    }

    private func loop() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                if mode == .qr { try await refreshQR() }
                if try await askAll() { return }
                failures = 0
                // Only the network's own notice goes once it answers again; «Код не подошёл» stays.
                if networkNotice { networkNotice = false; notice = nil }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                // A network that comes and goes is waited out; only the first QR's failure is shown as such.
                if case .starting = stage { stage = .failed(KeysStore.message(error)); return }
                if failures >= 3 { notice = KeysStore.message(error); networkNotice = true }
            }
            let days: Bool = { if case .waitingDays = stage { return true }; return false }()
            do { try await pause(days ? Self.pollDaysEvery : Self.pollEvery * Double(min(failures + 1, 5))) } catch { return }
        }
    }

    /// A new QR when there is none or the shown one is a minute old.
    private func refreshQR() async throws {
        let at = now()
        if let current, current.waiting != nil, at.timeIntervalSince(current.shownAt) < Self.qrLifetime { return }
        var made = try Offer.make(now: at)
        let link = made.link
        made.waiting = try await client.startSignInQR(id: link.id, request: link.request)
        try Task.checkCancellation()
        if let current, let waiting = current.waiting, waiting.expires > at { previous = current } else { previous = nil }
        current = made
        stage = .showing(qr: made.offer.qrText())
    }

    /// Asks about every link still waiting; true once the flow has ended (signed in, denied, expired).
    private func askAll() async throws -> Bool {
        if let resumed { return try await handle(try await client.pollSignIn(resumed), offer: nil, waiting: resumed) }
        for offer in [current, previous].compactMap({ $0 }) {
            guard let waiting = offer.waiting else { continue }
            if mode == .qr, waiting.expires <= now() { continue }
            if try await handle(try await client.pollSignIn(waiting), offer: offer, waiting: waiting) { return true }
        }
        return false
    }

    private func handle(_ answer: SignInAnswer, offer: Offer?, waiting: SignInWaiting) async throws -> Bool {
        switch answer {
        case .waiting(let until, let round):
            // The approving device showed a new code after this one answered: the typed one did not match.
            if let answered, let round, round > answered {
                self.answered = nil
                if case .code = stage { stage = .code(sent: false) }
                notice = Strings.Auth.approvalCodeWrong
                networkNotice = false
            }
            if let until, mode == .password {
                if stage != .waitingDays(until: until) { stage = .waitingDays(until: until) }
                // A wait begun on another launch keeps the link alive past the QR's minutes.
                var kept = waiting
                kept.expires = until
                keep(kept)
            }
            return false
        case .denied:
            // A scanned sign-in QR declined: a new one; a sign-in after the password ends.
            if mode == .qr { current = nil; previous = nil; return false }
            keep(nil)
            stage = .denied
            return true
        case .expired:
            if mode == .qr { return false }
            keep(nil)
            stage = .expired
            return true
        case .approved(let user, let grant):
            if let grant, let offer, let linked = try? offer.offer.accept(sealed: grant, accountId: user.id), let key = linked.account {
                KeysStore.signedIn = .init(account: user.id, key: key, cert: linked.cert, signer: offer.signer, deviceID: offer.deviceID)
            }
            keep(nil)
            task = nil
            signedIn(user)
            return true
        }
    }

    // MARK: Without another device

    func chooseRecovery() { notice = nil; stage = .recovery }
    func chooseWait() { notice = nil; stage = .waitIntro }
    /// «Показать QR-код» among the other ways: for an approving device of an older build, which scans.
    func chooseQR() {
        notice = nil
        if let current { stage = .showing(qr: current.offer.qrText()) }
    }
    /// Back to typing the code from a way without another device.
    func backToCode() {
        notice = nil
        stage = .code(sent: answered != nil)
    }

    // MARK: The code from the approving device

    /// The 6 digits the approving device shows: SPAKE2 on them with that device's message, and this device's QR sealed with
    /// the key it gives. A wrong code is not known here: that device fails to open the QR and shows a new code, which the
    /// next answer about the sign-in tells (`codeRound`). False when it did not go.
    @discardableResult func enterCode(_ typed: String) async -> Bool {
        let digits = typed.filter(\.isNumber)
        guard digits.count == Self.codeDigits, let offer = current, let waiting = offer.waiting, case .code = stage, !busy else { return false }
        busy = true; notice = nil
        defer { busy = false }
        do {
            let (round, theirs) = try await client.signInCode(waiting)
            guard let theirs, round > 0 else { notice = Strings.Auth.approvalCodeNotShown; return false }
            let exchange = try LinkCodeExchange(code: digits, sessionId: offer.offer.linkId(), side: .newDevice)
            let key = try exchange.finish(peer: theirs)
            try await client.answerSignInCode(waiting, round: round, message: exchange.message(), sealed: try key.sealQr(offer: offer.offer))
            answered = round
            if case .code = stage { stage = .code(sent: true) }
            return true
        } catch {
            notice = KeysStore.message(error)
            return false
        }
    }

    /// The recovery code opens the account key here; it certifies this very device, and the session and the device come
    /// together.
    func recover(code typed: String) async {
        guard let offer = current, let waiting = offer.waiting, let account = waiting.account, !busy else { return }
        guard let code = try? recoveryCodeNormalize(code: typed) else { notice = Strings.Keys.wrongRecoveryCode; return }
        busy = true; notice = nil
        defer { busy = false }
        do {
            let backup = try await client.signInBackup(waiting)
            let restored = try await Task.detached { try backupRestore(code: code, backup: backup, accountId: account) }.value
            let cert = try restored.account.issueCert(accountId: account, accountKeyVersion: restored.accountKeyVersion, deviceId: offer.deviceID,
                                                      signatureKey: try offer.signer.publicKey(), kind: .full,
                                                      createdAt: UInt64(now().timeIntervalSince1970))
            let user = try await client.recoverSignIn(waiting, cert: cert)
            var verified: [String: Data] = [:]
            for person in restored.verified { verified[person.accountId] = person.accountKey }
            KeysStore.signedIn = .init(account: user.id, key: restored.account, cert: cert, signer: offer.signer, deviceID: offer.deviceID,
                                       verified: verified)
            task?.cancel(); task = nil
            keep(nil)
            signedIn(user)
        } catch {
            notice = KeysStore.recoveryMessage(error)
        }
    }

    /// «Войти с Face ID»: a sign-in of its own, with its own key
    /// request; the wait after the password is left behind once it succeeds. A closed sheet says nothing.
    func signInWithPasskey(_ system: PasskeySystem) async {
        guard !busy else { return }
        busy = true; notice = nil
        defer { busy = false }
        do {
            let user = try await PasskeySignIn.run(client: client, system: system, now: now())
            task?.cancel(); task = nil
            keep(nil)
            signedIn(user)
        } catch PasskeyFailure.cancelled {
        } catch {
            notice = Passkey.message(error)
        }
    }

    /// «Получить код»: a letter to the account's address.
    func startWait() async {
        guard let waiting = current?.waiting, !busy else { return }
        busy = true; notice = nil
        defer { busy = false }
        do { stage = .waitCode(state: try await client.startSignInWait(waiting)) }
        catch { notice = KeysStore.message(error) }
    }
    /// The letter's code: the seven days begin, and this launch and the next ones wait for them.
    func confirmWait(code: String) async -> Bool {
        guard case .waitCode(let state) = stage, let waiting = current?.waiting, !busy else { return false }
        busy = true; notice = nil
        defer { busy = false }
        do {
            let until = try await client.confirmSignInWait(waiting, state: state, code: code.filter(\.isNumber))
            var kept = waiting
            kept.expires = until
            keep(kept)
            stage = .waitingDays(until: until)
            return true
        } catch {
            notice = KeysStore.message(error)
            return false
        }
    }
}
