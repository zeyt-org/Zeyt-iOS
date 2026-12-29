import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// A short sheet the height of what it holds (a token's card, the consent before a bot is asked), with the chat's theme.
enum FittedSheet {
    @MainActor static func present<V: View>(_ root: V, dark: Bool, from presenter: UIViewController, onDismiss: (() -> Void)? = nil) {
        let host = UIHostingController(rootView: AnyView(root.pairxTint().environment(\.colorScheme, dark ? .dark : .light)))
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        let width = presenter.view.bounds.width
        // Measured once for the sheet's width; a little more room for the grabber and the home indicator.
        let fit = host.sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height)).height + 28
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.custom { context in min(fit, context.maximumDetentValue) }]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
        if let onDismiss { host.presentationController?.delegate = DismissWatch.shared; DismissWatch.shared.watch(host, onDismiss) }
        presenter.present(host, animated: true)
    }

    /// Hears a sheet swiped away: that is «Отмена». A sheet closed by its own button is forgotten once it is gone.
    @MainActor final class DismissWatch: NSObject, UIAdaptivePresentationControllerDelegate {
        static let shared = DismissWatch()
        private struct Entry { weak var sheet: UIViewController?; let handler: () -> Void }
        private var entries: [Entry] = []
        func watch(_ sheet: UIViewController, _ handler: @escaping () -> Void) {
            entries.removeAll { $0.sheet == nil }
            entries.append(Entry(sheet: sheet, handler: handler))
        }
        func presentationControllerDidDismiss(_ controller: UIPresentationController) {
            guard let index = entries.firstIndex(where: { $0.sheet === controller.presentedViewController }) else { return }
            let handler = entries.remove(at: index).handler
            entries.removeAll { $0.sheet == nil }
            handler()
        }
    }
}

/// A paragraph of a short sheet without hyphens: SwiftUI's Text breaks Russian words («пере-давайте») where a sheet
/// this narrow has to wrap them, and these are texts read once, before a decision.
private struct SheetNote: UIViewRepresentable {
    let text: String
    var style: UIFont.TextStyle = .subheadline
    var color: UIColor = .secondaryLabel

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    func updateUIView(_ label: UILabel, context: Context) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.hyphenationFactor = 0
        // `.standard` lets the system hyphenate where it likes: plain word breaks only.
        paragraph.lineBreakStrategy = []
        label.lineBreakStrategy = []
        // The system hyphenates by the text's language (Russian: «пере-давайте»), whatever the paragraph says; English
        // rules find nothing to break in Cyrillic words.
        label.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: style), .foregroundColor: color,
                                                                             .paragraphStyle: paragraph, NSAttributedString.Key("NSLanguage"): "en"])
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? UIView.layoutFittingExpandedSize.width
        return CGSize(width: width, height: ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }
}

/// The header of a short sheet: its title and a neutral ✕, as the app's view-only sheets have.
private struct SheetHeader: View {
    let title: String
    let close: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Without hyphens, as the notes: a bot's or a community's name is never broken mid-word.
            SheetNote(text: title, style: .headline, color: .label).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            Button(action: close) {
                Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel(Strings.Common.close)
            .tint(.primary)
            .foregroundStyle(.primary)
        }
    }
}

/// A bot's token from its card in @Bots: never in the conversation itself — the
/// card holds a one-time ticket, and «Показать токен» asks the server for the token behind it. Shown in this sheet only,
/// copied for this device and for a few minutes.
struct BotTokenSheet: View {
    let bot: String
    let reveal: () async throws -> String
    @Environment(\.dismiss) private var dismiss
    @State private var token: String?
    @State private var busy = false
    @State private var failed = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: Strings.Bots.tokenTitle(bot)) { dismiss() }
            SheetNote(text: Strings.Bots.tokenNote)
            Group {
                if let token {
                    Text(token)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(String(repeating: "•", count: 24))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if failed {
                SheetNote(text: Strings.Bots.tokenFailed, style: .footnote, color: .systemRed)
            }
            if let token {
                Button {
                    // This device only, gone after a few minutes: a token is a key to the bot.
                    UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: token]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(180)])
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    copied = true
                } label: {
                    Label(copied ? Strings.Bots.tokenCopied : Strings.Bots.tokenCopy, systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .appButton(prominent: true)
            } else {
                Button {
                    Task { await show() }
                } label: {
                    Group {
                        if busy { ProgressView() } else { Text(failed ? Strings.Common.retry : Strings.Bots.tokenShow) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .appButton(prominent: true)
                .disabled(busy)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func show() async {
        // The ticket opens the token once: a second tap would be refused, and the sheet say it failed.
        guard !busy, token == nil else { return }
        busy = true; failed = false
        defer { busy = false }
        do { token = try await reveal() } catch { failed = true }
    }
}

/// Before the first query to a bot: who receives what. «Отмена», ✕ or a swipe keep the
/// typed text and send nothing.
struct BotConsentSheet: View {
    let bot: String
    let answer: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: Strings.Bots.consentTitle(bot)) { answer(false); dismiss() }
            SheetNote(text: Strings.Bots.consentText(bot), style: .body)
            Button {
                answer(true); dismiss()
            } label: {
                Text(Strings.Bots.consentAllow).frame(maxWidth: .infinity)
            }
            .appButton(prominent: true)
            Button {
                answer(false); dismiss()
            } label: {
                Text(Strings.Common.cancel).frame(maxWidth: .infinity)
            }
            .appButton()
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// A confirmation of a bot's step that needs its words read whole (adding a bot to a community): a fitted sheet, not the
/// narrow popover a toolbar button gets on iOS 26, where long names break mid-word. «Отмена», ✕ or a swipe do nothing.
struct BotConfirmSheet: View {
    let title: String
    let text: String
    let action: String
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: title) { dismiss() }
            SheetNote(text: text, style: .body)
            Button { dismiss(); confirm() } label: { Text(action).frame(maxWidth: .infinity) }
                .appButton(prominent: true)
            Button { dismiss() } label: { Text(Strings.Common.cancel).frame(maxWidth: .infinity) }
                .appButton()
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// Preview sheet for a `previewable` inline media item (the design notes `bot_inline_preview`):
/// loads a short-lived signed preview URL before sending, with «Отправить» and «Отмена» actions.
struct BotInlinePreviewSheet: View {
    let item: BotInlineItem
    let load: () async throws -> BotInlinePreview
    let onSend: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: BotInlinePreview?
    @State private var previewImage: UIImage?
    @State private var sent = false
    @State private var player: AVPlayer?
    @State private var busy = true
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: item.title ?? Strings.Bots.inlinePreviewTitle) { dismiss() }
            mediaArea
                .frame(maxWidth: .infinity)
                .frame(height: 240)
                .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let description = item.description, !description.isEmpty {
                SheetNote(text: description, style: .footnote, color: .pairxMuted)
            }
            Button {
                // A second tap while the sheet slides away would send it twice.
                guard !sent else { return }
                sent = true
                dismiss()
                onSend()
            } label: {
                Text(Strings.Bots.inlineSend).frame(maxWidth: .infinity)
            }
            .appButton(prominent: true)
            Button {
                dismiss()
            } label: {
                Text(Strings.Common.cancel).frame(maxWidth: .infinity)
            }
            .appButton()
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .top)
        .task { await fetch() }
        .onDisappear { player?.pause(); player = nil }
    }

    @ViewBuilder private var mediaArea: some View {
        if busy {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if failed {
            VStack(spacing: 12) {
                Text(Strings.Bots.inlinePreviewFailed)
                    .font(.subheadline)
                    .foregroundStyle(Color(uiColor: .pairxMuted))
                    .multilineTextAlignment(.center)
                Button(Strings.Common.retry) { Task { await fetch() } }
                    .appButton()
            }
            .padding(16)
        } else if let player {
            VideoPlayer(player: player)
                .onAppear { player.play() }
        } else if let previewImage {
            Image(uiImage: previewImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Image(systemName: item.kind == "photo" ? "photo" : "play.rectangle")
                .font(.largeTitle)
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func fetch() async {
        busy = true; failed = false
        defer { busy = false }
        do {
            let result = try await load()
            preview = result
            if result.url == DemoBots.thumbnail {
                if let url = Bundle.main.resourceURL?.appendingPathComponent("PairxDemo/encore.mp4") {
                    player = AVPlayer(url: url)
                }
                return
            }
            guard let url = result.httpsURL else { failed = true; return }
            if result.mime.hasPrefix("video/") || item.kind == "video" || item.kind == "gif" {
                player = AVPlayer(url: url)
            } else {
                var request = URLRequest(url: url)
                request.httpShouldHandleCookies = false
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) else { failed = true; return }
                previewImage = image
            }
        } catch {
            failed = true
        }
    }
}

extension ChatHostController {
    /// The token's sheet over the open @Bots chat.
    func showBotToken(ticket: String, bot: String) {
        guard let session, let nav = chatPresenter else { return }
        let store = session.store
        nav.whenFree {
            FittedSheet.present(BotTokenSheet(bot: bot) { try await store.revealBotToken(ticket: ticket) }, dark: session.current.dark, from: nav)
        }
    }

    /// Preview sheet for a `previewable` inline media item (long press on `BotInlineTile`).
    func showBotInlinePreview(item: BotInlineItem, queryID: String) {
        guard let session, let nav = chatPresenter else { return }
        let store = session.store
        let sheet = BotInlinePreviewSheet(item: item, load: {
            try await store.botInlinePreview(queryID: queryID, resultID: item.id)
        }, onSend: {
            _ = store.sendInlineResult(item)
        })
        nav.whenFree { FittedSheet.present(sheet, dark: session.current.dark, from: nav) }
    }

    /// Opens a bot's mini-app (`bot_web_app_open`) from a menu button, inline button, inline query button, or reply keyboard.
    func openBotWebApp(botUserID: String, conversationID: String?, action: WebAppAction, mode: String, buttonText: String? = nil) {
        guard let session, let nav = chatPresenter else { return }
        let store = session.store
        let dark = session.current.dark
        let sendData: (@MainActor (String) async throws -> Void)?
        if mode == "keyboard", let conversationID {
            let label = buttonText ?? ""
            sendData = { data in
                try await store.sendBotWebAppData(conversationID: conversationID, botUserID: botUserID, buttonText: label, data: data)
            }
        } else {
            sendData = nil
        }
        Task<Void, Never> { @MainActor [weak self] in
            if action.app_id.isEmpty, let url = action.httpsURL {
                self?.conversation?.openBotAddress(url, label: buttonText)
                return
            }
            do {
                let launch = try await store.openBotWebApp(botUserID: botUserID, conversationID: conversationID,
                                                           appID: action.app_id, startParam: action.start_param, mode: mode)
                let start = launch.start_param ?? action.start_param
                AppsRuntime.shared.open(appID: launch.app_id, start: start, dark: dark, from: nav, onBotSendData: sendData)
            } catch {
                store.onNotice?(Strings.Bots.menuWebApp, (error as? ChatError)?.message ?? Strings.Bots.webAppOpenFailed)
            }
        }
    }

    /// A bot's `switch_inline_query` / `switch_inline_query_chosen_chat` button: the chats to choose from, filtered by
    /// chat kind when `filter` is provided; the chosen one opens with `@bot query` in its field and the bot's results over it.
    func pickChatForInline(bot: String, query: String, filter: SwitchInlineChosenChat? = nil) {
        guard let session, let nav = chatPresenter else { return }
        let picker = UIHostingController(rootView: AnyView(EmptyView()))
        let offersSaved = filter.map { $0.allowsAny || $0.allow_user_chats } ?? true
        picker.rootView = AnyView(ForwardPicker(session: session, title: Strings.Bots.buttonsPickChat,
                                                allows: { filter?.allows($0) ?? true },
                                                offersSaved: offersSaved) { [weak picker, weak session] target in
            picker?.dismiss(animated: true) {
                guard let store = session?.store, let destination = target ?? store.saved else { return }
                store.startInline(bot: bot, query: query, in: destination)
            }
        } cancel: { [weak picker] in picker?.dismiss(animated: true) }
            .pairxTint().environment(\.colorScheme, session.current.dark ? .dark : .light))
        picker.sheetPresentationController?.detents = [.medium(), .large()]
        picker.sheetPresentationController?.prefersGrabberVisible = true
        nav.whenFree { nav.present(picker, animated: true) }
    }

    /// «через @бот» tapped, or a bot named elsewhere: the bot's page, as a person's.
    func showBot(username: String) {
        guard let session, !username.isEmpty else { return }
        let conversationID = session.store.selected?.id
        Task { @MainActor [weak self] in
            guard let info = try? await session.store.botInfo(username: username, conversationID: conversationID) else { return }
            self?.showPerson(.init(user: info.user_id, account: nil, name: info.name, username: info.username))
        }
    }
}
