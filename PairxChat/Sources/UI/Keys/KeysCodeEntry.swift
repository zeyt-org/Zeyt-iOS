import SwiftUI
import UIKit

/// The recovery code given back (owner), the same wherever it is asked for: from the
/// password manager, by the camera from the saved sheet, or — last — typed in. A code that came without typing goes on at
/// once; `submit` gets it in the form it is shown in.
struct KeysCodeEntry: View {
    var title = Strings.Keys.recoveryTitle
    var subtitle = Strings.RecoveryCode.enterNote
    /// The button under the typed code.
    let action: String
    var back: (() -> Void)?
    var closes = false
    /// One that may be put off (the reminder): the ✕ in the right corner, as «Сохраните доступ к переписке» has.
    var close: (() -> Void)?
    var busy = false
    /// Said under the field while it is busy.
    var progress = ""
    /// What the caller has to say: the code did not open the copy, no connection.
    var notice: String?
    var passwords: PasswordsSystem = KeysPasswords.system
    /// One more thing to do, in «Другие действия» under the button (the reminder: a new code when this one is lost).
    var other: (title: String, action: () -> Void)?
    /// The caller's notice is about the code before this one.
    let clear: () -> Void
    let submit: (String) async -> Void

    @State private var text = ""
    @State private var problem: String?
    @State private var scanning = false
    /// The system's sheet of passwords is up.
    @State private var picking = false
    @FocusState private var focused: Bool
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var code: String? { RecoveryRecord.code(typed: text) }

    var body: some View {
        Group {
            if scanning {
                KeysScanView(title: Strings.Keys.recoveryTitle, hint: Strings.RecoveryCode.scanHint, found: { scanned in
                    scanning = false
                    if case .code(let code) = RecoveryQR.read(scanned) { go(code) }
                }, close: { scanning = false }, refuse: { RecoveryQR.refusal(RecoveryQR.read($0)) }, files: true)
            } else {
                step
            }
        }
        .keysCover(paused: picking)
    }

    private var step: some View {
        AuthStep(title: title, subtitle: subtitle, back: back, closes: closes, busy: busy, close: close) {
            ProfileGroup {
                KeysWayRow(title: Strings.RecoveryCode.fromPasswords, action: pick) { PairxGlyph.image("key.horizontal", size: 19) }
                ProfileDivider()
                KeysWayRow(title: Strings.RecoveryCode.scan, action: { begin(); scanning = true }) { PairxGlyph.image("qrcode.viewfinder", size: 19) }
            }
            .disabled(busy || picking)
            ProfileGroup(Strings.RecoveryCode.manual) {
                TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $text, axis: .vertical)
                    .font(.system(.body, design: .monospaced)).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).lineLimit(2...4).focused($focused).submitLabel(.go)
                    // The keyboard's key: iOS 26 tells it here, the systems before put a new line into the text (below).
                    .onSubmit { if let code, !busy { go(code) } }
                    .disabled(busy)
                    .padding(16).accessibilityLabel(Strings.Keys.recoveryTitle)
            }
            .contentShape(Rectangle()).onTapGesture { focused = true }
            .padding(.top, 10)
            if busy, !progress.isEmpty { Text(progress).font(.footnote).foregroundStyle(muted) }
            AuthNotice(text: problem ?? notice ?? "")
        } actions: {
            AuthPrimaryButton(title: action, busy: busy, enabled: code != nil) { if let code { go(code) } }
            if let other {
                AuthOtherWays(title: Strings.Keys.moreActions) { Button(other.title, systemImage: "arrow.triangle.2.circlepath") { other.action() } }
                    // Not while the code is being checked: its answer would come over the other page.
                    .disabled(busy || picking)
            }
        }
        .onChange(of: text) { value in
            problem = nil
            // The return key; a pasted code may have it inside.
            guard value.hasSuffix("\n") else { return }
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let code, !busy { go(code) }
        }
    }

    private func begin() { focused = false; problem = nil; clear() }
    private func go(_ code: String) {
        begin()
        text = code
        Task { await submit(code) }
    }
    private func pick() {
        begin()
        picking = true
        Task {
            defer { picking = false }
            do {
                // Another record's password is neither shown nor sent anywhere.
                if let code = RecoveryRecord.code(try await passwords.pick()) { go(code) } else { problem = Strings.RecoveryCode.notInRecord }
            } catch PasswordsFailure.cancelled {
            } catch PasswordsFailure.nothing { problem = Strings.RecoveryCode.noRecord
            } catch { problem = Strings.RecoveryCode.passwordsFailed }
        }
    }
}

/// One way to keep the code or to give it back: the mark, the name with a line under it, and a tick once it is done.
struct KeysWayRow<Mark: View>: View {
    let title: String
    var note = ""
    var done = false
    let action: () -> Void
    @ViewBuilder let mark: () -> Mark
    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                mark().foregroundStyle(Color(uiColor: .pairxAccent)).frame(width: 30, height: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).foregroundStyle(Color(uiColor: .pairxText))
                    if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if done { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent)).accessibilityHidden(true) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(done ? .isSelected : [])
    }
}

/// The app switcher keeps a picture of the screen: a step with the recovery code on it is covered there by the same mark as
/// the app's lock, whether or not the lock is on. `paused`: one of the system's own sheets is up, and the step stays in view
/// under it; the picture is still covered.
private struct KeysCover: ViewModifier {
    let paused: Bool
    @State private var covered = false
    private let center = NotificationCenter.default
    func body(content: Content) -> some View {
        content
            .overlay {
                if covered {
                    ZStack {
                        Color(uiColor: .appBackground)
                        AppMark(size: 64)
                    }.ignoresSafeArea().accessibilityHidden(true)
                }
            }
            .onReceive(center.publisher(for: UIApplication.willResignActiveNotification)) { _ in if !paused { covered = true } }
            .onReceive(center.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in covered = true }
            .onReceive(center.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in covered = false }
    }
}
extension View {
    func keysCover(paused: Bool = false) -> some View { modifier(KeysCover(paused: paused)) }
}
