import SwiftUI

/// «Ключ входа» (owner): the account's passkey — whether
/// it is there, creating one and deleting it. It says plainly where the passkey is kept and who can open the chats with it.
/// Deleting a passkey or adding another waits an hour, as replacing the recovery code does.
struct KeysPasskeySheet: View {
    @ObservedObject var keys: KeysStore
    let close: () -> Void
    private enum Page { case overview, saved }
    @State private var page = Page.overview
    @State private var deleting: KeysAPI.Passkey?
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var list: [KeysAPI.Passkey] { keys.passkeys?.passkeys ?? [] }

    var body: some View {
        Group {
            switch page {
            case .overview: overview
            case .saved:
                AuthStep(title: Strings.Passkey.savedTitle, subtitle: Strings.Passkey.savedNote(PasskeyDevice.biometry), back: close, closes: true) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 64)).foregroundStyle(.green).frame(maxWidth: .infinity).padding(.top, 24)
                        .accessibilityHidden(true)
                } actions: {
                    AuthPrimaryButton(title: Strings.Common.done, action: close)
                }
            }
        }
        .holdsSheet(keys.busy)
        .onAppear { keys.clearNotice(); keys.refreshPasskeys() }
    }

    private var overview: some View {
        AuthStep(title: Strings.Passkey.title, subtitle: subtitle, back: close, closes: true, busy: keys.busy) {
            if list.isEmpty {
                Image(systemName: PasskeyDevice.biometry == "Touch ID" ? "touchid" : "faceid").font(.system(size: 72, weight: .light))
                    .foregroundStyle(Color(uiColor: .pairxAccent)).frame(maxWidth: .infinity).padding(.top, 48).accessibilityHidden(true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, passkey in
                        if index > 0 { Divider().padding(.leading, 60) }
                        row(passkey)
                    }
                }
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            AuthNotice(text: keys.notice ?? "")
        } actions: {
            if list.isEmpty {
                AuthPrimaryButton(title: Strings.Passkey.create, busy: keys.busy) { create() }
            } else {
                AuthSecondaryButton(title: Strings.Passkey.createAnother) { create() }.disabled(keys.busy)
            }
        }
        .alert(Strings.Passkey.deleteQuestion, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { passkey in
            Button(Strings.Passkey.deleteConfirm, role: .destructive) { Task { _ = await keys.deletePasskey(passkey.id) } }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { _ in Text(Strings.Passkey.deleteNote) }
    }

    private func row(_ passkey: KeysAPI.Passkey) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "person.badge.key.fill").font(.system(size: 19)).foregroundStyle(Color(uiColor: .pairxAccent)).frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(passkey.name.isEmpty ? Strings.Passkey.title : passkey.name).font(.body).foregroundStyle(Color(uiColor: .pairxText)).lineLimit(1)
                Text(Strings.Passkey.createdOn(passkey.createdAt.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(AppLanguage.locale))))
                    .font(.footnote).foregroundStyle(muted)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button(Strings.Passkey.delete) { deleting = passkey }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.red)
                .frame(minHeight: 44).disabled(keys.busy)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// A passkey that is there changes an hour after the change began: until then the sheet says when.
    private var subtitle: String {
        guard !list.isEmpty else { return Strings.Passkey.offerNote }
        if let wait = keys.passkeyWait {
            let time = wait.endsAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(AppLanguage.locale))
            return wait.endsAt > Date() ? Strings.Passkey.waitNote(time) : Strings.Passkey.waitReady
        }
        return Strings.Passkey.existsNote(PasskeyDevice.biometry)
    }
    private func create() {
        Task { if await keys.createPasskey(name: PasskeyDevice.name) { page = .saved } }
    }
}
