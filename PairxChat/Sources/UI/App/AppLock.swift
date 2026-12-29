import LocalAuthentication
import Security
import SwiftUI
import UIKit

/// «Код-пароль»: four digits asked when the app starts and when it returns
/// after the auto-lock time, Face ID or Touch ID instead of them where the phone has one; the app's picture in the app
/// switcher covered while it is on. It guards the chats, the grades and the marks alike. On the device only: signing out
/// turns it off. Its own window over the app's, so no screen under it changes. Port of AppLock.kt.
@MainActor final class AppLock: ObservableObject {
    static let shared = AppLock()

    /// The lock screen is up.
    @Published private(set) var locked = false
    /// Bumped when the settings change: the settings page reads them again.
    @Published private(set) var revision = 0
    /// «Забыли код-пароль?»: signs out (AppRoot sets it). The code is not recovered: the next sign-in is without it.
    var signOut: (() -> Void)?
    /// Why the sign-out it asked for did not go through (no network): said where the code is typed.
    @Published var notice = ""

    private var started = false
    private var leftAt: TimeInterval?
    private var window: UIWindow?
    private var observers: [NSObjectProtocol] = []
    private let defaults = UserDefaults.standard
    private static let key = "pairx.lock.v1", failuresKey = "pairx.lock.failures", waitKey = "pairx.lock.waitUntil"

    var settings: LockSettings? { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(LockSettings.self, from: $0) } }
    var enabled: Bool { settings != nil }
    private func save(_ value: LockSettings) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: Self.key) }
        if AppLockMark.state != .lost { AppLockMark.set(.on) }
        revision += 1
    }
    /// The device's time since it started: a changed clock neither shortens a wait nor locks early.
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Locked, and its window is not up yet: the screens under it draw nothing (AppRoot). The chats kept on the phone are
    /// there from the first frame, which may come before a window can be made.
    var uncovered: Bool { locked && window == nil }
    /// The app appeared: one with a passcode opens locked.
    func start() { prepare(); render(covered: false) }
    /// The same before the first screen is drawn, while there may be no scene to put the window in.
    func prepare() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.left() } },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.returned() } },
            // The app switcher's picture shows the cover, not the chats.
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.render(covered: true) } },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.render(covered: false) } },
        ]
        locked = enabled
        markLost()
    }
    /// The app had a passcode before it was deleted and installed again: the settings went with its files, the mark did
    /// not. Whoever deletes the app to get round the passcode does not get the protected chats that way (AppKeys). It
    /// stays so, whatever passcode is set or turned off here, until the owner confirms it.
    var lostWithTheApp: Bool { markLost(); return AppLockMark.state == .lost }
    func forgetLost() { AppLockMark.set(enabled ? .on : nil) }
    /// Before anything here can be changed: at the start, and when asked (a push may wake the app without its screens).
    private func markLost() {
        guard AppLockMark.state != .lost else { return }
        if enabled { AppLockMark.set(.on) } else if AppLockMark.state == .on { AppLockMark.set(.lost) }
    }
    private func left() { if !locked { leftAt = uptime } }
    private func returned() {
        let away = leftAt.map { uptime - $0 }
        leftAt = nil
        guard let settings, !locked, let away, LockPolicy.locksAfter(away, autoLockSeconds: settings.autoLockSeconds) else { return }
        locked = true; render(covered: false)
    }

    enum Attempt: Equatable { case opened, wrong(left: Int), wait(TimeInterval) }
    /// How long a wrong code still waits, 0 when the code may be typed.
    var waiting: TimeInterval {
        let failures = defaults.integer(forKey: Self.failuresKey)
        let until = LockPolicy.waitEnds(defaults.double(forKey: Self.waitKey), now: uptime, failures: failures)
        return max(0, until - uptime)
    }
    /// Checks the code off the main thread (PBKDF2); a wrong one counts towards the wait.
    func attempt(_ code: String) async -> Attempt {
        guard let settings else { unlock(); return .opened }
        if waiting > 0 { return .wait(waiting) }
        let right = await Task.detached(priority: .userInitiated) { Passcode.matches(code, settings) }.value
        if right {
            defaults.set(0, forKey: Self.failuresKey); defaults.removeObject(forKey: Self.waitKey)
            unlock(); return .opened
        }
        let failures = defaults.integer(forKey: Self.failuresKey) + 1
        let wait = LockPolicy.waitAfter(failures)
        defaults.set(failures, forKey: Self.failuresKey); defaults.set(uptime + wait, forKey: Self.waitKey)
        return wait > 0 ? .wait(wait) : .wrong(left: LockPolicy.freeTries - failures)
    }
    func unlock() { guard locked else { return }; locked = false; notice = ""; render(covered: false) }

    /// Turns the passcode on, or changes the code, keeping the other choices.
    func setCode(_ code: String) async {
        let before = settings, biometric = before?.biometric ?? biometricAvailable
        let autoLock = before?.autoLockSeconds ?? LockSettings.defaultAutoLock
        let value = await Task.detached(priority: .userInitiated) { Passcode.settings(code, biometric: biometric, autoLockSeconds: autoLock) }.value
        save(value)
        defaults.set(0, forKey: Self.failuresKey); defaults.removeObject(forKey: Self.waitKey)
    }
    func setBiometric(_ on: Bool) { if var value = settings { value.biometric = on; save(value) } }
    func setAutoLock(_ seconds: Int) { if var value = settings { value.autoLockSeconds = seconds; save(value) } }
    /// Off: from its settings, or by signing out (the next person signs in without it).
    func turnOff() {
        for key in [Self.key, Self.failuresKey, Self.waitKey] { defaults.removeObject(forKey: key) }
        if AppLockMark.state != .lost { AppLockMark.set(nil) }
        revision += 1
        locked = false; notice = ""; render(covered: false)
    }

    /// Whether the phone can ask for the face or the finger in place of the code, and which it is.
    var biometricAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }
    var biometricName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? "Touch ID" : "Face ID"
    }
    /// The system's Face ID sheet; cancelling it goes back to the digits.
    func askBiometric() {
        guard locked, settings?.biometric == true, biometricAvailable, waiting == 0 else { return }
        let context = LAContext()
        context.localizedCancelTitle = Strings.Settings.passcode
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: Strings.Lock.openApp) { success, _ in
            Task { @MainActor in if success { AppLock.shared.unlock() } }
        }
    }

    // MARK: Window

    /// The lock screen while locked; while the app is not active and has a passcode, a cover for the app switcher.
    private func render(covered: Bool) {
        let show = locked || (covered && enabled)
        guard show else { window?.isHidden = true; window = nil; return }
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .unattached }) else { return }
            let lock = UIWindow(windowScene: scene)
            lock.windowLevel = .alert + 1
            let host = UIHostingController(rootView: AppLockScreen(lock: self))
            host.view.backgroundColor = .appBackground
            lock.rootViewController = host
            lock.makeKeyAndVisible()
            window = lock
            revision += 1
        }
    }
}

/// That the app has a passcode, or had one before it was installed again: beside the session in the keychain, which
/// outlives the app. Not the code and nothing of it.
private enum AppLockMark {
    enum State: UInt8 { case on = 1, lost = 2 }
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.zeyt.session", kSecAttrAccount as String: "app-lock.v1"]
    /// What cannot be read counts as lost: the owner is asked.
    static var state: State? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value = (item as? Data)?.first else { return .lost }
        return State(rawValue: value) ?? .lost
    }
    static func set(_ state: State?) {
        guard let state else { SecItemDelete(query as CFDictionary); return }
        let value: [String: Any] = [kSecValueData as String: Data([state.rawValue]), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, value as CFDictionary) == errSecItemNotFound { SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil) }
    }
}

/// Four dots over one hidden digit field, as the code boxes of sign-in: the system's keyboard types, the dots show how far.
struct PasscodeDots: View {
    let label: String
    @Binding var code: String
    var enabled = true
    let done: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            TextField("", text: $code)
                .keyboardType(.numberPad).textContentType(nil).autocorrectionDisabled()
                .foregroundStyle(.clear).tint(.clear).focused($focused).disabled(!enabled)
                .accessibilityLabel(label).accessibilityValue(Strings.Lock.digitsEntered(code.count, Passcode.length))
                .onChange(of: code) { value in
                    let digits = String(value.filter(\.isNumber).prefix(Passcode.length))
                    if digits != value { code = digits; return }
                    if digits.count == Passcode.length { done(digits) }
                }
            HStack(spacing: 22) {
                ForEach(0..<Passcode.length, id: \.self) { index in
                    Circle().strokeBorder(Color(uiColor: .pairxMuted), lineWidth: index < code.count ? 0 : 1.5)
                        .background(Circle().fill(index < code.count ? Color(uiColor: .pairxText) : .clear))
                        .frame(width: 16, height: 16)
                }
            }.accessibilityHidden(true).allowsHitTesting(false)
        }
        .frame(height: 48).contentShape(Rectangle()).opacity(enabled ? 1 : 0.45)
        .onTapGesture { focused = true }
        .onAppear { focused = enabled }
        .onChange(of: enabled) { value in focused = value }
    }
}

/// The lock screen over the whole app: the logo, «Введите код-пароль», the dots, Face ID when it is on, and «Забыли
/// код-пароль?», which signs out (the code is not recovered). While unlocked it is only the cover.
struct AppLockScreen: View {
    @ObservedObject var lock: AppLock
    @State private var code = ""
    @State private var note = ""
    @State private var wrong = false
    @State private var checking = false
    @State private var wait: TimeInterval = 0
    @State private var forgetting = false
    /// What signing out would do to the protected chats, looked up as the question is asked.
    @State private var loss = KeysStore.SignOutLoss.unknown
    @State private var asked = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            AppMark(size: 64).padding(.bottom, 20)
            if lock.locked {
                Text(Strings.Lock.enter).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                PasscodeDots(label: Strings.Settings.passcode, code: $code, enabled: wait == 0 && !checking) { check($0) }.padding(.top, 24)
                Text(lock.notice.isEmpty ? note : lock.notice).font(.subheadline).foregroundStyle(wrong || !lock.notice.isEmpty ? Color.red : Color(uiColor: .pairxMuted))
                    .multilineTextAlignment(.center).frame(minHeight: 22).padding(.top, 12)
                if lock.settings?.biometric == true && lock.biometricAvailable {
                    Button(Strings.Lock.biometricSignIn(lock.biometricName)) { lock.askBiometric() }.foregroundStyle(Color(uiColor: .pairxAccent)).padding(.top, 20)
                }
                Button(Strings.Lock.forgot) { loss = AppSession.shared.signOutLoss; forgetting = true }.foregroundStyle(Color(uiColor: .pairxAccent)).padding(.top, 12)
            }
        }
        .padding(.horizontal, 32).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .foregroundStyle(Color(uiColor: .pairxText)).pairxTint()
        .onAppear { wait = lock.waiting; if wait > 0 { note = LockPolicy.waitText(wait) } }
        .onChange(of: lock.locked) { locked in if locked { asked = false; code = ""; note = ""; wrong = false; askOnce() } }
        .task { askOnce() }
        .onReceive(ticker) { _ in
            guard wait > 0 else { return }
            wait = lock.waiting
            note = wait > 0 ? LockPolicy.waitText(wait) : ""
        }
        .alert(Strings.Lock.forgot, isPresented: $forgetting) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Settings.signOut, role: .destructive) { if let signOut = lock.signOut { signOut() } else { lock.turnOff() } }
        } message: {
            // Signing out takes the keys of the protected chats off this iPhone: what opens them again is said here.
            switch loss {
            case .nothing: Text(Strings.Lock.forgotNote)
            case .unknown: Text(Strings.Lock.forgotUnknown)
            case .lost: Text(Strings.Lock.forgotLost)
            }
        }
    }

    /// Face ID first, once; the digits are under it when it is put away.
    private func askOnce() {
        guard lock.locked, !asked, UIApplication.shared.applicationState != .background else { return }
        asked = true
        lock.askBiometric()
    }

    private func check(_ value: String) {
        guard !checking else { return }
        checking = true
        Task {
            switch await lock.attempt(value) {
            case .opened: break
            case .wrong(let left): wrong = true; note = Strings.Lock.wrong(left)
            case .wait(let seconds): wrong = false; wait = seconds; note = LockPolicy.waitText(seconds)
            }
            code = ""; checking = false
        }
    }
}

/// Typing a new code twice (turning it on, or «Сменить код-пароль»): the second must match the first.
struct PasscodeEntryScreen: View {
    let done: () -> Void
    @State private var first: String?
    @State private var code = ""
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text(first == nil ? Strings.Lock.create : Strings.Lock.repeat).font(.title2.weight(.semibold)).multilineTextAlignment(.center).padding(.top, 24)
            Text(Strings.Lock.createNote).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                .multilineTextAlignment(.center).padding(.top, 8)
            PasscodeDots(label: first == nil ? Strings.Lock.new : Strings.Lock.repeat, code: $code, enabled: !saving) { typed($0) }
                .id(first == nil).padding(.top, 28)
            if !error.isEmpty { Text(error).font(.subheadline).foregroundStyle(.red).multilineTextAlignment(.center).padding(.top, 12) }
            Spacer()
        }
        .padding(.horizontal, 32).frame(maxWidth: .infinity)
        .navigationTitle(Strings.Settings.passcode).navigationBarTitleDisplayMode(.inline)
    }
    private func typed(_ value: String) {
        code = ""
        guard let earlier = first else { first = value; error = ""; return }
        guard earlier == value else { first = nil; error = Strings.Lock.mismatch; return }
        saving = true
        Task { await AppLock.shared.setCode(value); done(); dismiss() }
    }
}

/// «Код-пароль» in «Приватность и данные»: on, off, the code, Face ID and the auto-lock.
struct PasscodeSettings: View {
    @ObservedObject private var lock = AppLock.shared
    @State private var entering = false
    @State private var turningOff = false

    var body: some View {
        let settings = lock.settings
        VStack(alignment: .leading, spacing: 22) {
            if let settings {
                ProfileGroup {
                    ProfileRow(icon: "lock", tint: Color(uiColor: .pairxAccent), title: Strings.Lock.change, plain: true) { entering = true }
                }
                if lock.biometricAvailable {
                    ProfileGroup(footer: Strings.Lock.biometricNote(lock.biometricName)) {
                        ProfileCell { Toggle(Strings.Lock.biometricToggle(lock.biometricName), isOn: Binding(get: { settings.biometric }, set: { lock.setBiometric($0) })) }
                    }
                }
                ProfileGroup(footer: Strings.Lock.autoLockNote) {
                    ProfileCell {
                        Text(Strings.Lock.autoLock)
                        Spacer(minLength: 8)
                        Picker(Strings.Lock.autoLock, selection: Binding(get: { settings.autoLockSeconds }, set: { lock.setAutoLock($0) })) {
                            ForEach(LockSettings.autoLock, id: \.seconds) { Text($0.title).tag($0.seconds) }
                        }.labelsHidden()
                    }
                }
                ProfileGroup(footer: Strings.Lock.switcherNote) {
                    ProfileRow(icon: "lock.open", tint: .red, title: Strings.Lock.turnOff, chevron: false, destructive: true, plain: true) { turningOff = true }
                }
            } else {
                Text(Strings.Lock.intro)
                    .font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)).padding(.horizontal, 16)
                ProfileGroup {
                    ProfileRow(icon: "lock", tint: Color(uiColor: .pairxAccent), title: Strings.Lock.turnOn, plain: true) { entering = true }
                }
            }
        }
        .id(lock.revision)
        .sheet(isPresented: $entering) { NavigationStack { PasscodeEntryScreen {} } }
        .alert(Strings.Lock.turnOffQuestion, isPresented: $turningOff) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Lock.turnOffShort, role: .destructive) { lock.turnOff() }
        } message: { Text(Strings.Lock.turnOffNote) }
    }
}
