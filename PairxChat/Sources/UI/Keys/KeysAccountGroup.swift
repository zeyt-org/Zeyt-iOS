import SwiftUI

/// «Сквозное шифрование» in «Аккаунт»: whether this device is confirmed, confirming another one, and
/// the recovery code. Nothing shows while the server or this build does not do end-to-end encryption.
struct KeysAccountGroup: View {
    @ObservedObject var keys: KeysStore
    let model: AccountPresentation
    @State private var chooseWay = false
    private var accent: Color { Color(uiColor: .pairxAccent) }

    var body: some View {
        switch keys.phase {
        case .off, .checking: EmptyView()
        case .failed(let message):
            ProfileGroup(Strings.Keys.section, footer: message) {
                ProfileRow(icon: "lock.shield", tint: accent, title: Strings.Common.retry, plain: true) { keys.retry() }
            }
        case .unconfirmed:
            ProfileGroup(Strings.Keys.section, footer: Strings.Keys.sectionUnconfirmedNote) {
                ProfileRow(icon: "lock.shield", tint: accent, title: Strings.Keys.confirmThisDevice, value: Strings.Keys.notConfirmed, plain: true) { model.openConfirm?() }
            }
        case .confirmed:
            ProfileGroup(Strings.Keys.section, footer: keys.accessAtRisk ? Strings.KeepAccess.sectionNote : Strings.Keys.sectionNote) {
                ProfileRow(icon: "checkmark.shield", tint: accent, title: Strings.Keys.thisDevice, value: Strings.Keys.confirmed, chevron: false, plain: true) {}
                    .disabled(true)
                // As long as nothing would bring the person back without this iPhone (KeysKeepAccess.swift).
                if keys.accessAtRisk {
                    ProfileDivider()
                    ProfileRow(icon: "exclamationmark.shield", tint: .orange, title: Strings.KeepAccess.title, plain: true, wraps: true) { model.open(.keepAccess) }
                }
                if keys.replacement != nil {
                    ProfileDivider()
                    ProfileRow(icon: "exclamationmark.shield", tint: .orange, title: Strings.Keys.stolenUnfinished, plain: true) { model.open(.stolen) }
                }
                ProfileDivider()
                ProfileRow(icon: "qrcode.viewfinder", tint: accent, title: Strings.Keys.approveDevice, plain: true) { chooseWay = true }
                ProfileDivider()
                ProfileRow(icon: "key.horizontal", tint: accent, title: Strings.Keys.recoveryTitle,
                           value: keys.backup?.exists == true ? Strings.Keys.recoveryOn : Strings.Keys.recoveryOff, plain: true) { model.open(.recovery) }
                // «Ключ входа», beside the recovery code: the other way back without another device (iOS 18, and a
                // service that does passkeys).
                if keys.passkeysShown {
                    ProfileDivider()
                    ProfileRow(icon: "person.badge.key", tint: accent, title: Strings.Passkey.title,
                               value: keys.passkeys?.passkeys.isEmpty == false ? Strings.Passkey.on : Strings.Passkey.off, plain: true) { model.open(.passkey) }
                }
            }
            .confirmationDialog(Strings.Keys.approveDevice, isPresented: $chooseWay, titleVisibility: .visible) {
                Button(Strings.Keys.scanQr) { model.open(.approveScan) }
                Button(Strings.Keys.showCode) { model.open(.approveCode) }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: { Text(Strings.Keys.approveWayNote) }
        }
    }
}
