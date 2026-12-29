import SwiftUI

/// «Сохраните доступ к переписке» (owner):
/// nothing would bring the person back to the protected chats if this iPhone were lost. The main way is the passkey, the
/// other one the recovery code; before iOS 18, or where the service has no passkeys, the code alone. It comes by itself
/// over the list of chats (AppShell `offerAccess`) and opens from its row in «Аккаунт». Closing it puts it off.
struct KeysKeepAccessSheet: View {
    @ObservedObject var keys: KeysStore
    let close: () -> Void
    private enum Page { case offer, passkeyMade, code }
    @State private var page = Page.offer
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        Group {
            switch page {
            case .offer: offer
            case .passkeyMade:
                AuthStep(title: Strings.Passkey.savedTitle, subtitle: Strings.Passkey.savedNote(PasskeyDevice.biometry), close: close) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 64)).foregroundStyle(.green).frame(maxWidth: .infinity).padding(.top, 24)
                        .accessibilityHidden(true)
                } actions: {
                    AuthPrimaryButton(title: Strings.Common.done, action: close)
                }
            case .code: KeysRecoverySheet(keys: keys, start: .create, back: { page = .offer }, close: close)
            }
        }
        .holdsSheet(keys.busy)
        .onAppear { keys.clearNotice() }
        .onDisappear { keys.keepAccessClosed() }
    }

    private var offer: some View {
        let passkey = keys.passkeysShown
        return AuthStep(title: Strings.KeepAccess.title, subtitle: passkey ? Strings.KeepAccess.passkeyNote(PasskeyDevice.biometry) : Strings.KeepAccess.codeNote,
                        busy: keys.busy, close: close) {
            Image(systemName: passkey ? (PasskeyDevice.biometry == "Touch ID" ? "touchid" : "faceid") : "key.horizontal").font(.system(size: 72, weight: .light))
                .foregroundStyle(Color(uiColor: .pairxAccent)).frame(maxWidth: .infinity).padding(.top, 32).padding(.bottom, 24).accessibilityHidden(true)
            AuthNotice(text: keys.notice ?? "")
            if passkey { Text(Strings.KeepAccess.passkeyLimit).font(.footnote).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true) }
        } actions: {
            if passkey {
                AuthPrimaryButton(title: Strings.KeepAccess.turnOn(PasskeyDevice.biometry), busy: keys.busy) {
                    Task { if await keys.createPasskey(name: PasskeyDevice.name) { page = .passkeyMade } }
                }
                AuthSecondaryButton(title: Strings.KeepAccess.createCode) { page = .code }.disabled(keys.busy)
            } else {
                AuthPrimaryButton(title: Strings.KeepAccess.createCode) { page = .code }
            }
        }
    }
}

/// What a new account key closes and what it does not touch: before the seven days of a sign-in, while they go on, and
/// before a new key. Never «навсегда»: the other person can give a personal chat's history back.
struct KeysLossList: View {
    private var muted: Color { Color(uiColor: .pairxMuted) }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(Strings.KeepAccess.lostTitle) {
                row(Strings.KeepAccess.lostChats, lost: true)
                ProfileDivider(inset: 52)
                row(Strings.KeepAccess.lostNotes, lost: true)
                ProfileDivider(inset: 52)
                row(Strings.KeepAccess.lostFiles, lost: true)
            }
            ProfileGroup(Strings.KeepAccess.keptTitle, footer: Strings.KeepAccess.keptNote) {
                row(Strings.KeepAccess.keptAccount, lost: false)
                ProfileDivider(inset: 52)
                row(Strings.KeepAccess.keptOpen, lost: false)
            }
        }
    }
    private func row(_ text: String, lost: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: lost ? "xmark" : "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(lost ? Color.red : Color.green)
                .frame(width: 22).accessibilityHidden(true)
            Text(text).font(.body).foregroundStyle(Color(uiColor: .pairxText)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 44)
    }
}
