import SwiftUI
import UIKit

// Apps in a group's video chat and in a personal call, as Discord's Activities and
// SharePlay: someone in the call picks an app, it goes to the call's chat as a message, and everyone in the call opens that
// one instance over it. Port of CallApps.kt and the apps part of CallCenter.kt.

extension CallStore {
    /// Who started the video chat's app, as its plaque says it: «Вы запустили», «Запустил(а) Маша».
    var appStarter: String? {
        guard let app else { return nil }
        if app.started_by == selfID { return Strings.Calls.appYouStarted }
        guard !app.started_by.isEmpty, let name = resolve(app.started_by)?.name, !name.isEmpty else { return isGroup ? Strings.Calls.appStartedVideoChat : Strings.Calls.appStartedCall }
        return Strings.Calls.appStartedBy(name)
    }
}

extension CallCenter {
    /// The chat of the call I am in, where its apps go: the group of a video chat, the dialog of a personal call once answered.
    private func callChat() -> Conversation? {
        // A call people were added to is of no chat: no app is opened in it.
        guard let store, !store.phase.ended, store.kind != .party, store.isGroup || store.phase == .active else { return nil }
        return chatSession?.store.conversations.first { $0.id == store.conversationID }
    }

    /// «Приложение» on the call's screen: the server opens apps in calls, and I may send one to the call's chat (in a group:
    /// write and attach; in a dialog: no block).
    func appsOffered() -> Bool {
        guard let session = chatSession, let group = callChat(), AppsRuntime.shared.backend != nil,
              session.config.preview || session.store.client.supports("call_apps") else { return false }
        return session.store.canSendApp(to: group)
    }

    /// The control's «Приложение»: the choice of one, or what can be done with the one running.
    func appButton() { if store?.app == nil { chooseApp() } else { appActions() } }

    /// «Открыть» the video chat's app; its starter and admins also change or stop it.
    func appActions() {
        guard let store, let app = store.app, let presenter = screenPresenter() else { return }
        let sheet = UIAlertController(title: app.name, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Calls.openAppNamed(app.name), style: .default) { [weak self] _ in self?.openApp() })
        if store.mayChangeApp {
            if appsOffered() { sheet.addAction(UIAlertAction(title: Strings.Calls.changeApp, style: .default) { [weak self] _ in self?.chooseApp() }) }
            sheet.addAction(UIAlertAction(title: store.isGroup ? Strings.Calls.stopForAll : Strings.Calls.stop, style: .destructive) { [weak self] _ in self?.stopApp() })
        }
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        sheet.overrideUserInterfaceStyle = .dark
        presenter.whenFree { presenter.present(sheet, animated: true) }
    }

    /// The same choice as the attachments' «Приложение», over the call; the one chosen goes to the call's chat and opens for
    /// everyone.
    private func chooseApp() {
        guard let store, let backend = AppsRuntime.shared.backend, let group = callChat(), let presenter = screenPresenter() else { return }
        guard store.mayChangeApp else { notice(Strings.Calls.changeAppRule); return }
        var sheet: UIViewController?
        let picker = AppPickerSheet(backend: backend, video: true) { [weak self] app in
            sheet?.dismiss(animated: true)
            self?.launch(app, in: group, call: store)
        }
        let host = UIHostingController(rootView: picker.environment(\.colorScheme, .dark))
        host.overrideUserInterfaceStyle = .dark
        sheet = host
        presenter.whenFree { presenter.present(host, animated: true) }
    }

    private func launch(_ app: AppRef, in group: Conversation, call: CallStore) {
        guard let session = chatSession else { return }
        Task { [weak self] in
            do {
                let message = try await session.store.sendAppNow(app, to: group)
                guard let self, self.store === call else { return }
                try await call.setApp(CallApp(message_id: message.id, app_id: app.id, name: message.app?.name ?? app.name, started_by: session.store.selfID))
                self.openApp()
            } catch { self?.notice((error as? ChatError)?.message ?? (call.isGroup ? Strings.Calls.appFailedVideoChat : Strings.Calls.appFailedCall)) }
        }
    }

    /// The video chat's app over the app, dark like every call screen, with the video chat's strip under its header; the call
    /// goes to its capsule meanwhile.
    func openApp() {
        guard let store, let app = store.app, let model = currentModel else { return }
        let author = app.started_by == store.selfID ? Strings.Calls.youLower : store.resolve(app.started_by)?.name
        minimize()
        // The call's window slides away first: the app opens over the chat beneath it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            // Opened again or hung up meanwhile: the app would come up unseen, or of a call that is over.
            guard CallCenter.shared.store === store, store.minimized, let presenter = AppsRuntime.topController() else { return }
            let strip = VideoChatStripController(rootView: VideoChatStrip(model: model, messageID: app.message_id) { CallCenter.shared.expand() })
            AppsRuntime.shared.openInChat(messageID: app.message_id, author: author, dark: true, from: presenter, conversation: store.conversationID,
                                          appID: app.app_id, strip: strip)
        }
    }

    private func stopApp() {
        guard let store else { return }
        Task { [weak self] in
            do { try await store.setApp(nil) } catch { self?.notice((error as? ChatError)?.message ?? Strings.Calls.appStopFailed) }
        }
    }

    /// The call screen's own controller, for sheets over the video chat; one on its way out presents nothing (`whenFree`).
    private func screenPresenter() -> UIViewController? {
        guard let root = callScreenWindow?.rootViewController else { return nil }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private func notice(_ text: String) {
        guard let presenter = screenPresenter() ?? AppsRuntime.topController() else { return }
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        alert.overrideUserInterfaceStyle = .dark
        presenter.whenFree { presenter.present(alert, animated: true) }
    }
}

/// The video chat's app on its screen, above the tiles: the app's square and name, who started it, «Открыть». The whole
/// plaque opens the app; its starter and the group's admins get «Сменить приложение» and «Остановить» from the button beside it.
struct VideoChatAppBar: View {
    @ObservedObject var model: CallScreenModel
    private var store: CallStore { model.store }

    var body: some View {
        if let app = store.app {
            HStack(spacing: 12) {
                AppIconView(name: app.name, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(store.appStarter ?? "").font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Strings.Common.open).font(.subheadline.weight(.semibold)).foregroundStyle(Color.friendsOnAccentFill)
                    .padding(.horizontal, 16).frame(minHeight: 36).background(Color(uiColor: .pairxAccentFill), in: Capsule())
                    .accessibilityHidden(true)
                if store.mayChangeApp {
                    CallRoundButton(symbol: "ellipsis", label: Strings.Calls.appActions) { CallCenter.shared.appActions() }
                }
            }
            .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
            .callGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { CallCenter.shared.openApp() }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Strings.Calls.appA11y(app.name, store.isGroup ? Strings.Calls.inVideoChatLower : Strings.Calls.inCallLower, store.appStarter ?? ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { CallCenter.shared.openApp() }
        }
    }
}

/// The strip's host under the app's header: sized by the strip, and the capsule comes back once the app closes.
final class VideoChatStripController: UIHostingController<VideoChatStrip> {
    override init(rootView: VideoChatStrip) {
        super.init(rootView: rootView)
        sizingOptions = .intrinsicContentSize
        view.backgroundColor = .clear
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        CallCenter.shared.strip(rootView.token, shown: false)
    }
}

extension CallCenter {
    /// The strip of the call I am in, for any app opened meanwhile (AppsRuntime): inside an app the call is a strip under its
    /// header, as for the call's own app, not the capsule over it.
    func ongoingStrip() -> UIViewController? {
        guard let store, !store.phase.ended, store.phase != .incoming, let model = currentModel else { return nil }
        return VideoChatStripController(rootView: VideoChatStrip(model: model, messageID: nil) { CallCenter.shared.expand() })
    }
}

/// The video chat under the header of its app: the faces in it, the speaker's ringed, the microphone, and the way back to
/// the video chat — a tap anywhere else on it. It goes once the video chat ends, I leave it, or it opens another app.
/// Under any other app opened during a call (`messageID` nil) it stays until the call ends.
struct VideoChatStrip: View {
    @ObservedObject var model: CallScreenModel
    let messageID: String?
    let back: () -> Void
    /// This strip in CallCenter's count of the strips on screen.
    let token = UUID()
    @Environment(\.colorScheme) private var scheme
    private var store: CallStore { model.store }
    private var live: Bool {
        CallCenter.shared.store === store && !store.phase.ended && (messageID == nil || store.app?.message_id == messageID)
    }

    var body: some View {
        if live {
            let people = store.everyone
            let speaking = people.first { $0.speaking && !$0.isLocal }
            let line = store.isGroup ? speaking.map { Strings.Calls.speakingNamed($0.name) } ?? PairxChatController.members(people.count) : store.title
            HStack(spacing: 10) {
                HStack(spacing: -8) {
                    ForEach(people.prefix(4)) { person in
                        CallAvatar(name: CallImages.face(person), avatarURL: person.avatarURL, size: 28, id: person.userID)
                            .padding(2).background(Circle().fill(Color(uiColor: .appBackground)))
                            .overlay(Circle().strokeBorder(person.speaking ? Color(uiColor: .pairxAccent) : .clear, lineWidth: 2))
                    }
                }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.isVoice ? store.title : store.isGroup ? Strings.Group.videoChat : Strings.Profile.call).lineLimit(1).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
                    Text(line).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Button { store.toggleMicrophone() } label: {
                    Image(systemName: store.local.micOn ? "mic.fill" : "mic.slash.fill").font(.body.weight(.semibold))
                        .foregroundStyle(store.local.micOn ? Color(uiColor: .pairxText) : .red)
                        .frame(width: 40, height: 40).background(Color(uiColor: .pairxText).opacity(0.1), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(store.local.micOn ? Strings.Calls.micOffAction : Strings.Calls.micOnAction)
                Button(action: back) { Text(store.isGroup ? Strings.Calls.backToVideoChat : Strings.Calls.backToCall).lineLimit(1).fixedSize() }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxAccent))
                    .padding(.horizontal, 6).frame(minHeight: 44).accessibilityHidden(true)
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
            .background(Color(uiColor: .pairxText).opacity(scheme == .dark ? 0.10 : 0.06), in: Capsule())
            .contentShape(Capsule())
            .onTapGesture(perform: back)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(store.isGroup ? Strings.Calls.videoChatBackA11y(line) : Strings.Calls.callBackA11y(store.title))
            // While it shows, it stands for the call's capsule; once it goes (the call ended, another app), the capsule returns.
            .onAppear { CallCenter.shared.strip(token, shown: true) }
            .onDisappear { CallCenter.shared.strip(token, shown: false) }
        }
    }
}
