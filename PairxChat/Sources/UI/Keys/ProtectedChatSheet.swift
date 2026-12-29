import SwiftUI
import UIKit

extension Notification.Name {
    /// «Подтвердить» under a protected chat's message on an iPhone that is not confirmed (`Message.confirmDeviceURL`).
    static let zeytConfirmDevice = Notification.Name("zeyt.keys.confirmDevice")
}

/// «Сквозное шифрование»: what the line «Сообщения ниже защищены…» of a chat opens —
/// what protection means in plain words, and «Код безопасности» for the one who wants to check it.
struct ProtectedChatSheet: View {
    /// Opens «Код безопасности» of this chat's person; nil where there is none to compare («Заметки», no keys here yet).
    var openCode: (() -> Void)?
    var close: () -> Void
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var markSize: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: "lock.fill").font(.system(size: markSize, weight: .semibold)).foregroundStyle(Color(uiColor: .pairxAccent))
                        .frame(width: 76, height: 76).background(Color(uiColor: .pairxAccent).opacity(0.14), in: Circle())
                        .padding(.top, 34).padding(.bottom, 6).accessibilityHidden(true)
                    Text(Strings.Chat.protectedTitle).font(.system(size: titleSize, weight: .bold)).multilineTextAlignment(.center)
                    Text(Strings.Chat.protectedText).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
                }.padding(.horizontal, 28).frame(maxWidth: .infinity)
            }
            VStack(spacing: 14) {
                if let openCode {
                    AuthPrimaryButton(title: Strings.Keys.safetyTitle) { openCode() }
                    AuthSecondaryButton(title: Strings.Common.done) { close() }
                } else {
                    AuthPrimaryButton(title: Strings.Common.done) { close() }
                }
            }.padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 20)
        }
        .presentationDetents([.height(openCode == nil ? 400 : 480), .large])
        .presentationDragIndicator(.visible)
    }
}

extension PairxChatController {
    /// A tap on «Ключ безопасности … изменился. Сверить код»: the code itself.
    func showSafetyCode() { whenFree { [weak self] in self?.presentSafetyCode() } }
    private func presentSafetyCode() {
        guard let selected = snapshot?.selected, !selected.is_saved, let keys = AppKeys.shared.store, keys.phase == .confirmed,
              let peer = selected.peer_account ?? (keys.isPreview ? "demo:" + selected.name : nil), !peer.isEmpty else { return }
        let code = UIHostingController(rootView: KeysSafetySheet(keys: keys, peer: peer, name: selected.name) { [weak self] in self?.dismiss(animated: true) })
        code.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
        present(code, animated: true)
    }

    /// A tap on the line where the chat's protection begins.
    func showProtectedInfo() { whenFree { [weak self] in self?.presentProtectedInfo() } }
    private func presentProtectedInfo() {
        guard let selected = snapshot?.selected, selected.protected else { return }
        // The code is compared with a person, on a confirmed device: «Заметки» have nobody to compare with.
        let keys = AppKeys.shared.store
        // The demo's people have no account id: a sample one shows the screen, as in their profile (PeerProfilePage).
        let peer = selected.is_saved ? nil : selected.peer_account ?? (keys?.isPreview == true ? "demo:" + selected.name : nil)
        var openCode: (() -> Void)?
        if let keys, keys.phase == .confirmed, let peer, !peer.isEmpty {
            openCode = { [weak self] in
                self?.dismiss(animated: true) {
                    guard let self else { return }
                    let code = UIHostingController(rootView: KeysSafetySheet(keys: keys, peer: peer, name: selected.name) { [weak self] in self?.dismiss(animated: true) })
                    code.overrideUserInterfaceStyle = self.traitCollection.userInterfaceStyle
                    self.present(code, animated: true)
                }
            }
        }
        let sheet = UIHostingController(rootView: ProtectedChatSheet(openCode: openCode) { [weak self] in self?.dismiss(animated: true) })
        sheet.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
        if let presentation = sheet.sheetPresentationController {
            // As tall as what it says: no empty half of a screen under the words.
            let height: CGFloat = openCode == nil ? 380 : 440
            presentation.detents = [.custom(identifier: .init("protected")) { context in min(height, context.maximumDetentValue) }, .large()]
            presentation.prefersGrabberVisible = true
        }
        present(sheet, animated: true)
    }
}
